# frozen_string_literal: true

require 'httpx'
require 'httpx/plugins/follow_redirects'

module Html2rss
  class RequestService
    ##
    # HTTPX plugin and single owner of which request headers may reach another origin.
    #
    # HTTPX +:follow_redirects+ strips only Authorization and Cookie on a cross-origin hop and builds every
    # hop's headers from the first request, so config +headers+ would reach other origins. This plugin
    # replaces that rule. Caller headers
    # (Authorization, Cookie, config +headers+) are anchored on the configured request URL for the whole
    # session ({Context#credential_origin}): a request chain keeps them only while every request stays on
    # that origin. Once the chain leaves it, every later request gets {CROSS_ORIGIN_HEADERS} alone, including
    # a hop back to the origin, a Retry-After re-entry and the terminal-redirect retry. A follow-up to the
    # page an initial redirect landed on is another origin too, so it gets the safe headers alone.
    module RedirectHeaderFilter
      # Request headers that may follow a request to another origin (scheme, host or port differs).
      CROSS_ORIGIN_HEADERS = %w[user-agent accept accept-language accept-encoding].freeze

      ##
      # Header scope of one request chain; it narrows for good once the chain leaves its origin.
      class Scope
        ##
        # @param origin [Html2rss::Url] URL whose origin may receive every caller header
        def initialize(origin)
          @origin = origin
        end

        ##
        # @param url [Html2rss::Url] next request target in the chain
        # @param headers [Hash] caller headers
        # @return [Hash] +headers+ while the chain stays on the origin, else only {CROSS_ORIGIN_HEADERS}
        def headers_for(url, headers)
          @left_origin ||= !Policy.same_origin?(url, @origin)
          return headers unless @left_origin

          headers.select { |name, _value| CROSS_ORIGIN_HEADERS.include?(name.downcase) }
        end
      end

      ##
      # @param klass [Class] HTTPX session class
      # @return [void]
      def self.load_dependencies(klass)
        klass.plugin(:follow_redirects)
      end

      ##
      # Turns off HTTPX's own credential strip on leaving the origin: it compares origins by spelling
      # (+EXAMPLE.COM:443+ differs from +example.com+), and {Scope} is the single owner of that decision.
      # @param options [HTTPX::Options]
      # @return [HTTPX::Options]
      def self.extra_options(options)
        options.merge(allow_auth_to_other_origins: true)
      end

      # Declares +:redirect_headers+, a callable +(url, headers) -> headers+ backed by the chain's {Scope}.
      # HTTPX freezes option values, so the session gets a closure and the caller keeps the mutable {Scope}.
      module OptionsMethods
        private

        def option_redirect_headers(value) = value
      end

      # Filters the headers HTTPX builds for each redirect hop.
      module InstanceMethods
        private

        # Replaces HTTPX's own header rule (it skips +super+), so {Scope} alone decides.
        # HTTPX hands in the request in flight and a +URI+; the chain's first request holds the caller headers.
        # {Html2rss::Url} drops default ports so origins compare like {Policy} does.
        # HTTPX only calls +#delete+ and +#to_h+ on the result, so a Hash serves.
        # +:redirect_headers+ is required: every session that loads this plugin sets it.
        def redirect_request_headers(request, redirect_uri, session_options)
          headers = (request.root_request || request).headers
          session_options.redirect_headers.call(Url.from_absolute(redirect_uri), headers.to_h)
        end
      end
    end
  end
end
