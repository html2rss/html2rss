# frozen_string_literal: true

require 'ipaddr'

module Html2rss
  class RequestService
    ##
    # Cloud metadata endpoints (AWS, AWS IPv6, Alibaba, Azure, GCP). {NetworkGuard} denies them even when the
    # operator allows private networks; it decodes embedded IPv4 forms before asking {.address?}.
    module MetadataEndpoints
      # Metadata hostnames.
      HOSTS = Set['metadata.google.internal'].freeze
      # Metadata addresses.
      IP_RANGES = %w[169.254.169.254/32 fd00:ec2::254/128 100.100.100.200/32 168.63.129.16/32]
                  .map { |range| IPAddr.new(range) }.freeze

      ##
      # @param address [IPAddr] native (non-mapped) address
      # @return [Boolean] whether the address itself is a metadata endpoint
      def self.address?(address) = IP_RANGES.any? { |range| range.include?(address) }
    end
  end
end
