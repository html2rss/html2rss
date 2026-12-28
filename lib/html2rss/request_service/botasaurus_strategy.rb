# frozen_string_literal: true

require 'httpx'
require 'json'
require 'securerandom'

module Html2rss
  class RequestService
    ##
    # Strategy to delegate fetching to a Botasaurus scrape API.
    class BotasaurusStrategy < Strategy # rubocop:disable Metrics/ClassLength -- transport + cookie-jar retry stay co-located
      # Content-Type negotiation for the scrape API transport hop.
      TRANSPORT_ACCEPT = 'application/json'
      # Disable compressed bodies so HTTPX returns raw JSON without implicit decoding surprises.
      TRANSPORT_ENCODING = 'identity'
      # Correlates each POST /scrape with botasaurus-scrape-api request logs.
      REQUEST_ID_HEADER = 'X-Request-Id'

      private

      # `scrape` guards each body itself so the cookie replay can fall back on a block.
      def skip_postflight? = true

      # With a stored jar, tries the cheap HTTP tier first; cookies never reach the browser tier,
      # so a block falls back to a plain scrape without them.
      def fetch
        stored = jar.stored
        return scrape({}) unless replay?(stored)

        replay(stored)
      end

      def replay?(stored) = botasaurus_options[:execution_mode] != 'browser' && jar.replayable?(stored)

      def replay(stored)
        response = scrape(stored, execution_mode: 'request')
        jar.replayed(:pass, stored)
        response
      rescue BlockedSurfaceDetected
        jar.replayed(:block, stored)
        scrape({})
      end

      def scrape(stored, overrides = {})
        parsed_response = post_scrape_request(stored, overrides)
        raise_from_error!(parsed_response) if parsed_response.is_a?(BotasaurusContract::Error)

        response = build_response(parsed_response)
        guard_body!(response)
        jar.refresh(stored, response.cookies)
        response
      end

      def jar
        @jar ||= CookieJar.new(
          host: ctx.url.host, scraper_base_url: scraper_base_url.to_s, proxy: botasaurus_options[:proxy],
          user_agent: botasaurus_options[:user_agent] || ctx.headers['User-Agent']
        )
      end

      def botasaurus_options = ctx.request.fetch(:botasaurus, {})

      def post_scrape_request(stored, overrides)
        @scraper_request_id = next_scraper_request_id
        Log.event(:debug, 'botasaurus.scrape_request', **correlation_fields)
        contract = contract(stored, overrides)
        payload = JSON.generate(contract.request_payload)
        response = client.post(scrape_endpoint, body: payload, headers: post_headers(@scraper_request_id))
        raise response.error if response.is_a?(HTTPX::ErrorResponse)

        contract.parse_response(response)
      end

      def scrape_endpoint = "#{scraper_base_url.to_s.chomp('/')}/scrape"

      # The scraper rejects an ID still in use and names its working directory after it, so each POST sends its
      # own: the caller's ID plus 8 random hex digits, or a fresh UUID when the caller gave none.
      def next_scraper_request_id
        return SecureRandom.uuid unless ctx.request_id

        "#{ctx.request_id}.#{SecureRandom.hex(4)}"
      end

      def correlation_fields = { **super, scraper_request_id: @scraper_request_id }.compact

      def build_response(parsed_response)
        Response.new(
          body: parsed_response.html,
          headers: parsed_response.headers,
          url: response_url(parsed_response.final_url),
          status: parsed_response.status,
          transport_meta: parsed_response.transport_meta,
          captured_responses: public_captures(parsed_response.xhr_responses),
          cookies: parsed_response.cookies
        )
      end

      # A capture feeds article extraction only when its URL passes the public-network check applied to the
      # final URL. Cross-origin public hosts (APIs) are legitimate; anything else is dropped, not fatal.
      def public_captures(captures)
        denials = {}
        captures.select { |capture| public_capture?(capture, denials) }
      end

      # +denials+ memoizes the verdict per host for one call, so a host costs a single DNS lookup.
      def public_capture?(capture, denials)
        url = Url.from_absolute_web(capture.fetch('url'))
        reason = denials.fetch(url.host) { denials[url.host] = denial_reason(url) }
        return true unless reason

        log_dropped(reason, capture)
        false
      rescue Html2rss::InvalidUrl => error
        log_dropped(error.class.name, capture)
        false
      end

      def denial_reason(url)
        ctx.policy.enforce_public_network!(url)
      rescue PrivateNetworkDenied, UnresolvableHost => error
        error.class.name
      end

      def log_dropped(reason, capture)
        Log.event(:warn, 'botasaurus.capture_dropped', reason:, endpoint: Response.redacted_endpoint(capture),
                                                       **correlation_fields)
      end

      def raise_from_error!(error)
        err = if error.challenge_block?
                BlockedSurfaceDetected.new("Blocked surface detected: #{error.challenge_message}")
              elsif error.timeout?
                log_timeout!(reason: 'botasaurus_upstream')
                RequestTimedOut.new(error.failure_message, timeout_phase: error.timeout_phase)
              else
                BotasaurusServiceFailed.new(error.failure_message)
              end
        err.transport_meta = error.transport_meta
        raise err
      end

      # The remote browser follows redirects itself, so its final URL gets the same hop check HTTPX applies.
      def response_url(final_url)
        url = parse_final_url(final_url)
        return ctx.url unless url

        ctx.policy.validate_redirect!(from_url: ctx.url, to_url: url, origin_url: ctx.origin_url,
                                      relation: ctx.relation, advertisement: ctx.advertisement)
        url
      end

      def parse_final_url(final_url)
        Html2rss::Url.from_absolute_web(final_url)
      rescue Html2rss::InvalidUrl
        nil
      end

      def contract(stored, overrides)
        options = botasaurus_options.merge(overrides)
        options = options.except(:cookies, :headers) unless ctx.caller_credentials?
        headers = RedirectHeaderFilter::Scope.new(ctx.credential_origin).headers_for(ctx.url, ctx.headers)
        BotasaurusContract.new(url: ctx.url, headers:, options:, stored_cookies: stored)
      end

      def client
        timeout = attempt_timeout_seconds.to_f
        @client ||= HTTPX.with(headers: client_headers, timeout: client_timeouts(timeout), resolver_class: :system)
      end

      def client_timeouts(timeout)
        {
          operation_timeout: timeout,
          connect_timeout: [ctx.policy.connect_timeout_seconds, timeout].min,
          read_timeout: timeout,
          request_timeout: timeout,
          total_request_timeout: timeout
        }
      end

      def client_headers
        {
          'User-Agent' => RequestService::DEFAULT_USER_AGENT,
          'Accept' => TRANSPORT_ACCEPT,
          'Accept-Encoding' => TRANSPORT_ENCODING
        }
      end

      def post_headers(request_id)
        { 'Content-Type' => 'application/json', REQUEST_ID_HEADER => request_id }
      end

      def attempt_timeout_seconds
        @attempt_timeout_seconds ||= begin
          budget = ctx.budget.effective_timeout_seconds
          [budget, BotasaurusContract::SCRAPE_TIMEOUT_SECONDS + BotasaurusContract::TRANSPORT_BUFFER_SECONDS].min
        end
      end

      def scraper_base_url
        @scraper_base_url ||= begin
          unless RequestService.botasaurus_configured?
            raise BotasaurusNotConfigured, 'BOTASAURUS_SCRAPER_URL is required for strategy=botasaurus.'
          end

          Html2rss::Url.for_channel(ENV.fetch('BOTASAURUS_SCRAPER_URL'))
        rescue Html2rss::InvalidUrl => error
          raise BotasaurusNotConfigured, "BOTASAURUS_SCRAPER_URL is invalid: #{error.message}"
        end
      end

      def translate_connection_error(error)
        # The underlying message can carry the service host and port, so only its class is reported.
        raise BotasaurusConnectionFailed, "Botasaurus service unreachable (#{error.class})"
      end
    end
  end
end
