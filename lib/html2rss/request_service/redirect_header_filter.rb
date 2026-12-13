# frozen_string_literal: true

require 'httpx'
require 'httpx/plugins/follow_redirects'

module Html2rss
  class RequestService
    ##
    # HTTPX plugin and single owner of which request headers may reach another origin.
    #
    # HTTPX +:follow_redirects+ strips only Authorization, and only when the previous hop's origin
    # differs, while it re-sends the first request's headers on every hop. This plugin keeps caller
    # headers (Authorization, Cookie, config +headers+) only for URLs on the origin of the URL the
    # caller asked for, or of the page a follow-up came from (+:header_origin+); every other hop
    # gets {CROSS_ORIGIN_HEADERS} alone.
    module RedirectHeaderFilter
      # Request headers that may follow a request to another origin (scheme, host or port differs).
      CROSS_ORIGIN_HEADERS = %w[user-agent accept accept-language accept-encoding].freeze

      ##
      # @param url [Html2rss::Url] request target
      # @param origin [Html2rss::Url] URL whose origin may receive every caller header
      # @param headers [Hash] request headers
      # @return [Hash] +headers+ on the same origin, else only {CROSS_ORIGIN_HEADERS}
      def self.headers_for(url, origin:, headers:)
        return headers if Policy.same_origin?(url, origin)

        headers.select { |name, _value| CROSS_ORIGIN_HEADERS.include?(name.to_s.downcase) }
      end

      ##
      # @param klass [Class] HTTPX session class
      # @return [void]
      def self.load_dependencies(klass)
        klass.plugin(:follow_redirects)
      end

      # Declares +:header_origin+, the URL whose origin keeps caller headers across redirects.
      module OptionsMethods
        private

        def option_header_origin(value) = value
      end

      # Filters the headers HTTPX builds for each redirect hop.
      module InstanceMethods
        private

        # Replaces HTTPX's own Authorization rule (it skips +super+), so this module alone decides.
        # HTTPX hands in a +URI+; {Html2rss::Url} drops default ports so origins compare like {Policy} does.
        # +:header_origin+ is required: every session that loads this plugin sets it.
        def redirect_request_headers(_original_uri, redirect_uri, headers, session_options)
          target = Html2rss::Url.from_absolute(redirect_uri.to_s)
          HTTPX::Headers.new(RedirectHeaderFilter.headers_for(target, origin: session_options.header_origin,
                                                                      headers: headers.to_h))
        end
      end
    end
  end
end
