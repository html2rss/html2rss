# frozen_string_literal: true

require 'ipaddr'
require 'resolv'
require 'socket'
require 'timeout'

module Html2rss
  class RequestService
    ##
    # Enforces public-network reachability for request targets.
    #
    # Owns DNS resolution, host denylist, and blocked IP ranges. Callers go through
    # {Policy} so SSRF/origin rules stay single-homed on the public façade.
    class NetworkGuard
      # Hostnames treated as local/private surfaces.
      LOCAL_HOSTS = Set['localhost', 'localhost.localdomain'].freeze
      # IP ranges blocked when private networks are disabled. Single owner: a spec pins that it covers
      # every HTTPX +:ssrf_filter+ range (NAT64 and 6to4 are decoded via {#embedded_ipv4}; +IPAddr#native+ decodes
      # IPv4-mapped and IPv4-compatible forms, so those never reach this list).
      # RFC 8215 local-use NAT64 (64:ff9b:1::/48) and Teredo (2001::/32, client address obfuscated) are denied whole.
      BLOCKED_IP_RANGES = %w[
        0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24
        192.0.2.0/24 192.88.99.0/24 192.168.0.0/16 198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/4
        240.0.0.0/4 ::/128 ::1/128 100::/64 2001:10::/28 2001:20::/28 2001:db8::/32 fe80::/10 fc00::/7
        ff00::/8
        64:ff9b:1::/48 2001::/32
      ].map { |range| IPAddr.new(range) }.freeze
      # Denial messages by reason; only the private one points at the operator opt-in.
      DENIALS = {
        private: ->(url) { "Private network target denied for #{url}. #{PrivateNetworkDenied::POLICY}" },
        metadata: ->(url) { "Cloud metadata target denied for #{url}" }
      }.freeze
      private_constant :DENIALS
      # RFC 6052 well-known NAT64 prefix; the last 32 bits embed an IPv4 address.
      NAT64_PREFIX = IPAddr.new('64:ff9b::/96')
      # 6to4 (RFC 3056); bits 16..47 embed an IPv4 address. Decoded only to deny private embeds;
      # the HTTPX filter still denies all of 2002::/16 at connect.
      SIX_TO_FOUR_PREFIX = IPAddr.new('2002::/16')
      # A host whose last label is a number (WHATWG "ends in a number") is an IPv4 address to a browser.
      # Unless it is a canonical literal, libcs disagree on it (0177.0.0.1 is 127.0.0.1 to glibc,
      # 177.0.0.1 to macOS), so such alternate notations are denied without resolving.
      NUMERIC_LABEL = /\A(?:0x\h*|\d+)\z/i

      # +getaddrinfo+ codes that mean the name does not exist, not that the resolver is down;
      # +EAI_NODATA+ is absent on some libcs.
      NOT_FOUND_CODES = [Socket::EAI_NONAME, (Socket::EAI_NODATA if defined?(Socket::EAI_NODATA))].compact.freeze
      private_constant :NOT_FOUND_CODES

      ##
      # @param allow_private_networks [Boolean] whether private network targets are allowed
      # @param resolver [Socket, Resolv] DNS resolver used for hostname classification.
      #   +Socket+ (the default) uses +getaddrinfo+; any other resolver is Resolv-shaped
      #   and must implement +each_address+.
      def initialize(allow_private_networks:, resolver: Socket)
        @allow_private_networks = allow_private_networks ? true : false
        @resolver = resolver
        freeze
      end

      ##
      # Rejects URLs whose host is denylisted or resolves to a blocked address.
      #
      # @param url [Html2rss::Url] destination URL
      # @return [void]
      # @raise [PrivateNetworkDenied] if the target resolves to a private address
      # @raise [UnresolvableHost] if private networks are denied and the host cannot be looked up (fail closed)
      def enforce_public_network!(url)
        reason = denial_reason(url.host.delete_suffix('.'))
        raise PrivateNetworkDenied, DENIALS.fetch(reason).call(url) if reason
      end

      ##
      # @param address [IPAddr] resolved address
      # @return [Boolean] true when the address (or the IPv4 it embeds) is a cloud metadata endpoint
      def metadata_ip?(address) = embedded_match?(address) { |native| MetadataEndpoints.address?(native) }

      ##
      # Single owner of the IP allow/deny decision. IPv6 forms that embed an IPv4 address
      # (IPv4-mapped, NAT64 64:ff9b::/96, 6to4) are allowed only if the embedded IPv4 is.
      #
      # @param address [IPAddr] resolved address
      # @return [Boolean] true when the address must be denied
      def blocked_ip?(address)
        embedded_match?(address) { |native| BLOCKED_IP_RANGES.any? { |range| range.include?(native) } }
      end

      ##
      # @param address [IPAddr] native (non-mapped) address
      # @return [IPAddr, nil] the IPv4 embedded in a NAT64 or 6to4 address, else nil
      def embedded_ipv4(address)
        if NAT64_PREFIX.include?(address)
          IPAddr.new_ntoh(address.hton[12..])
        elsif SIX_TO_FOUR_PREFIX.include?(address)
          IPAddr.new_ntoh(address.hton[2, 4])
        end
      end

      private

      attr_reader :resolver

      # Applies +test+ to the address and, recursively, to the IPv4 it embeds (mapped, NAT64, 6to4).
      def embedded_match?(address, &)
        native = address.native
        return true if yield(native)

        embedded = embedded_ipv4(native)
        !embedded.nil? && embedded_match?(embedded, &)
      end

      # @return [Symbol, nil] +:metadata+ (denied even when opted in), +:private+, or nil
      def denial_reason(host)
        return :metadata if MetadataEndpoints::HOSTS.include?(host)
        return :private if !allow_private_networks? && blocked_host?(host)

        address_denial(resolved_ip_addresses(host))
      rescue UnresolvableHost
        raise unless allow_private_networks? # opted in: the metadata check has nothing to see, HTTPX fails at connect

        nil
      end

      def address_denial(addresses)
        return :metadata if addresses.any? { |address| metadata_ip?(address) }

        :private if !allow_private_networks? && addresses.any? { |ip| blocked_ip?(ip) }
      end

      def allow_private_networks?
        @allow_private_networks
      end

      # +host+ comes from {Html2rss::Url}, which lowercases it; {.enforce_public_network!} drops a trailing dot.
      def blocked_host?(host)
        LOCAL_HOSTS.include?(host) || MetadataEndpoints::HOSTS.include?(host) || host.end_with?('.localhost') ||
          (NUMERIC_LABEL.match?(host.split('.').last) && parse_ip(host).nil?)
      end

      def resolved_ip_addresses(host)
        literal = parse_ip(host)
        return [literal] if literal

        addresses = resolver == Socket ? addresses_from_getaddrinfo(host) : addresses_from_each_address(host)
        raise UnresolvableHost, host if addresses.empty?

        addresses
      rescue Resolv::ResolvError
        raise UnresolvableHost, host
      rescue SocketError, SystemCallError, Timeout::Error => error
        raise UnresolvableHost.new(host, temporary: !not_found?(error))
      end

      # Only "no such name" is permanent; resolver outages (EAI_AGAIN), timeouts and anything unclear may pass.
      def not_found?(error)
        error.is_a?(Socket::ResolutionError) && NOT_FOUND_CODES.include?(error.error_code)
      end

      def addresses_from_each_address(host)
        [].tap do |addresses|
          resolver.each_address(host) do |address|
            parsed = parse_ip(address)
            addresses << parsed if parsed
          end
        end
      end

      def addresses_from_getaddrinfo(host)
        resolver.getaddrinfo(host, nil).filter_map do |entry|
          parse_ip(entry[3])
        end
      end

      def parse_ip(value)
        IPAddr.new(value)
      rescue IPAddr::AddressFamilyError, IPAddr::InvalidAddressError
        nil
      end
    end
  end
end
