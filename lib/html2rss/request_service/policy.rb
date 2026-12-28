# frozen_string_literal: true

require 'socket'

module Html2rss
  class RequestService
    ##
    # Enforcer for the runtime request envelope of a single feed build.
    #
    # Public façade for request limits, same-origin/follow-up rules, and
    # network reachability. DNS/host/IP enforcement lives on {NetworkGuard}.
    #
    # Follow-ups stay on the origin (scheme, host, port) unless the relation is
    # +:advertised_feed+ and the URL is listed in the page's {FeedAdvertisement}; redirects
    # of such a request may change host over +https+. Budget, scheme, public-network
    # and response-size guards apply to every request and hop either way.
    class Policy # rubocop:disable Metrics/ClassLength -- request envelope rules stay co-located
      # Hard ceiling for configured max_requests during a feed build.
      MAX_REQUESTS_CEILING = 10

      # Default response-size ceiling (10 MiB); owns both streamed and decompressed defaults.
      MAX_RESPONSE_BYTES = 10 * 1024 * 1024

      # Decompressed-size allowance for syndication (RSS/Atom/XML feed) responses (32 MiB); HTML keeps
      # {MAX_RESPONSE_BYTES}. Long podcast feeds routinely exceed the HTML ceiling.
      MAX_FEED_RESPONSE_BYTES = 32 * 1024 * 1024

      # Default policy values used when request controls are not explicitly set.
      DEFAULTS = {
        connect_timeout_seconds: Integer(ENV.fetch('HTML2RSS_CONNECT_TIMEOUT_SECONDS', 5)),
        read_timeout_seconds: Integer(ENV.fetch('HTML2RSS_READ_TIMEOUT_SECONDS', 10)),
        total_timeout_seconds: Integer(ENV.fetch('HTML2RSS_TOTAL_TIMEOUT_SECONDS', 30)),
        max_redirects: 10,
        max_response_bytes: MAX_RESPONSE_BYTES,
        max_decompressed_bytes: MAX_RESPONSE_BYTES,
        max_requests: 1,
        allow_private_networks: false,
        allow_cross_origin_followups: false
      }.freeze

      ##
      # @param connect_timeout_seconds [Integer] maximum connection setup time
      # @param read_timeout_seconds [Integer] maximum read stall time
      # @param total_timeout_seconds [Integer] maximum total request time
      # @param max_redirects [Integer] maximum redirect count
      # @param max_response_bytes [Integer] maximum streamed response bytes
      # @param max_decompressed_bytes [Integer] maximum final body size
      # @param max_requests [Integer] maximum requests per feed build
      # @param allow_private_networks [Boolean] whether private network targets are allowed
      # @param allow_cross_origin_followups [Boolean] whether follow-up requests may leave the origin host
      # @param resolver [#each_address] DNS resolver used for hostname classification
      def initialize(connect_timeout_seconds: DEFAULTS[:connect_timeout_seconds], # rubocop:disable Metrics/MethodLength, Metrics/ParameterLists
                     read_timeout_seconds: DEFAULTS[:read_timeout_seconds],
                     total_timeout_seconds: DEFAULTS[:total_timeout_seconds],
                     max_redirects: DEFAULTS[:max_redirects],
                     max_response_bytes: DEFAULTS[:max_response_bytes],
                     max_decompressed_bytes: DEFAULTS[:max_decompressed_bytes],
                     max_requests: DEFAULTS[:max_requests],
                     allow_private_networks: DEFAULTS[:allow_private_networks],
                     allow_cross_origin_followups: DEFAULTS[:allow_cross_origin_followups],
                     resolver: Socket)
        @connect_timeout_seconds = Option.integer(:connect_timeout_seconds, connect_timeout_seconds, min: 1)
        @read_timeout_seconds = Option.integer(:read_timeout_seconds, read_timeout_seconds, min: 1)
        @total_timeout_seconds = Option.integer(:total_timeout_seconds, total_timeout_seconds, min: 1)
        @max_redirects = Option.integer(:max_redirects, max_redirects, min: 0)
        @max_response_bytes = Option.integer(:max_response_bytes, max_response_bytes, min: 1)
        @max_decompressed_bytes = Option.integer(:max_decompressed_bytes, max_decompressed_bytes, min: 1)
        @max_requests = [Option.integer(:max_requests, max_requests, min: 1), MAX_REQUESTS_CEILING].min
        @allow_private_networks = allow_private_networks ? true : false
        @allow_cross_origin_followups = allow_cross_origin_followups ? true : false
        @network_guard = NetworkGuard.new(allow_private_networks: @allow_private_networks, resolver:)
        freeze
      end

      attr_reader :connect_timeout_seconds,
                  :read_timeout_seconds,
                  :total_timeout_seconds,
                  :max_redirects,
                  :max_response_bytes,
                  :max_decompressed_bytes,
                  :max_requests

      ##
      # Streamed-size ceiling applied before the content type is known: the feed allowance, so the
      # per-type decompressed check ({#max_decompressed_bytes_for}) decides.
      #
      # @return [Integer]
      def max_stream_bytes = feed_allowance(max_response_bytes)

      ##
      # @param response [Html2rss::RequestService::Response]
      # @return [Integer] decompressed-body ceiling for this response: the feed allowance for syndication
      def max_decompressed_bytes_for(response) = response.feed_response? ? max_inflate_bytes : max_decompressed_bytes

      ##
      # Decompressed-size ceiling applied while a body is inflated, before the content type is known: the feed
      # allowance, so the per-type check ({#max_decompressed_bytes_for}) decides.
      #
      # @return [Integer]
      def max_inflate_bytes = feed_allowance(max_decompressed_bytes)

      ##
      # @return [Boolean] whether private network targets may be requested
      def allow_private_networks?
        @allow_private_networks
      end

      ##
      # @return [Boolean] whether follow-up requests may leave the initial origin
      def allow_cross_origin_followups?
        @allow_cross_origin_followups
      end

      ##
      # @return [Float] the longest one strategy execute may take: connect plus read timeout
      def attempt_timeout_seconds = (connect_timeout_seconds + read_timeout_seconds).to_f

      ##
      # @return [Array] the policy fields that shape a fetched response (for response caching)
      def cache_key
        [allow_private_networks?, max_redirects, max_response_bytes, max_decompressed_bytes]
      end

      ##
      # Returns the default request policy.
      #
      # @return [Policy] a default, frozen policy instance
      # rubocop:disable-next Layout/ClassStructure
      def self.default
        new
      end

      ##
      # Whether two URLs share an origin (scheme, host, and port).
      #
      # @param url [Html2rss::Url]
      # @param other [Html2rss::Url]
      # @return [Boolean]
      def self.same_origin?(url, other)
        [url.scheme, url.host, url.port] == [other.scheme, other.host, other.port]
      end

      ##
      # Validates whether a request target is permitted for the given context.
      #
      # @param url [Html2rss::Url] destination URL
      # @param origin_url [Html2rss::Url] initial URL of the feed build
      # @param relation [Symbol] logical reason for the request
      # @param advertisement [FeedAdvertisement, nil] the page's advertised feeds (+:advertised_feed+ only)
      # @return [void]
      # @raise [CrossOriginFollowUpDenied] if a follow-up leaves the origin host
      # @raise [PrivateNetworkDenied] if the target resolves to a private address
      def validate_request!(url:, origin_url:, relation:, advertisement: nil)
        enforce_same_origin!(url, origin_url, relation) do
          advertised_feed?(origin_url, relation, advertisement) && advertisement.advertises?(url)
        end
        network_guard.enforce_public_network!(url)
      end

      ##
      # Rejects a URL whose host is denylisted or resolves to a blocked address, with no origin checks
      # (for responses a remote browser captured, which may legitimately come from other public hosts).
      #
      # @param url [Html2rss::Url] address to check
      # @return [void]
      # @raise [PrivateNetworkDenied] if the target resolves to a private address
      def enforce_public_network!(url)
        network_guard.enforce_public_network!(url)
      end

      ##
      # Charges one more redirect of a chain (an HTTP redirect or a followed meta refresh) against the limit.
      #
      # @param hops [Integer] redirects the chain has made, this one included
      # @return [void]
      # @raise [RedirectLimitReached] if the chain is longer than +max_redirects+
      def enforce_redirect_limit!(hops)
        raise RedirectLimitReached, "Too many redirects (limit #{max_redirects})" if hops > max_redirects
      end

      ##
      # Validates a redirect hop before it is followed.
      #
      # @param from_url [Html2rss::Url] URL that produced the redirect
      # @param to_url [Html2rss::Url] redirect destination
      # @param origin_url [Html2rss::Url] initial URL of the feed build
      # @param relation [Symbol] logical reason for the request
      # @param advertisement [FeedAdvertisement, nil] the page's advertised feeds (+:advertised_feed+ only)
      # @return [void]
      # @raise [UnsupportedUrlScheme] if the redirect downgrades from HTTPS to HTTP
      # @raise [CrossOriginFollowUpDenied] if a follow-up hop leaves the origin host
      # @raise [PrivateNetworkDenied] if the hop resolves to a private address
      def validate_redirect!(from_url:, to_url:, origin_url:, relation:, advertisement: nil)
        if from_url.scheme == 'https' && to_url.scheme == 'http'
          raise UnsupportedUrlScheme.new("Redirect downgraded from #{from_url} to #{to_url}",
                                         retry_url: to_url.with_scheme('https'))
        end

        enforce_same_origin!(to_url, origin_url, relation) do
          advertised_feed?(origin_url, relation, advertisement) && to_url.scheme == 'https'
        end
        network_guard.enforce_public_network!(to_url)
      end

      private

      # Only the default HTML ceiling widens; an explicitly configured limit is kept as given.
      def feed_allowance(limit) = limit == MAX_RESPONSE_BYTES ? MAX_FEED_RESPONSE_BYTES : limit

      attr_reader :network_guard

      # Yields only for a cross-origin follow-up: a truthy block admits it.
      def enforce_same_origin!(url, origin_url, relation)
        return if relation == :initial || allow_cross_origin_followups?

        enforce_follow_up_scheme!(url, origin_url)
        return if self.class.same_origin?(url, origin_url) || yield

        raise CrossOriginFollowUpDenied, "Cross-origin follow-up denied for #{url}"
      end

      # The proof must come from the page this follow-up originates from; an unfrozen one was not built by
      # {FeedAdvertisement.from_document}.
      def advertised_feed?(origin_url, relation, advertisement)
        relation == :advertised_feed && advertisement.instance_of?(FeedAdvertisement) && advertisement.frozen? &&
          self.class.same_origin?(advertisement.page_url, origin_url)
      end

      def enforce_follow_up_scheme!(url, origin_url)
        return unless origin_url.scheme == 'https' && url.scheme == 'http'

        raise UnsupportedUrlScheme.new("Follow-up downgraded from https to http for #{url}",
                                       retry_url: url.with_scheme('https'))
      end
    end
  end
end
