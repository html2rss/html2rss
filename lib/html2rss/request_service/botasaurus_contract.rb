# frozen_string_literal: true

require 'json'

module Html2rss
  class RequestService
    ##
    # Maps html2rss request/response handling to botasaurus-scrape-api OpenAPI 2.0
    # +ScrapeRequest+ / +ScrapeSuccess+ / +ScrapeError+ (sibling +openapi.yaml+).
    class BotasaurusContract
      # Closed set from OpenAPI ExecutionMode.
      EXECUTION_MODES = Set['auto', 'request', 'browser'].freeze
      # Closed set from OpenAPI NavigationMode.
      NAVIGATION_MODES = Set['auto', 'get', 'google_get', 'google_get_bypass'].freeze
      # Closed set from OpenAPI ErrorCategory.
      ERROR_CATEGORIES = Set['timeout', 'challenge_block', 'navigation_error', 'metadata_error', 'validation'].freeze

      # ScrapeRequest properties except +url+ (html2rss supplies the target URL).
      REQUEST_OPTION_KEYS = %i[
        execution_mode navigation_mode max_retries wait_for_selector wait_timeout_seconds
        scroll block_images block_images_and_css block_trackers
        wait_for_complete_page_load user_agent headers cookies window_size lang timezone headless proxy caller
      ].freeze

      # Navigation-only headers Chromium sets itself (lowercase); never forwarded. Forwarded caller headers go to
      # the scrape API, which scopes them to the target URL's origin (browser and request tiers) and sends
      # +cookies+ only to the target host. Navigation-only values would break the page's own XHR/fetch calls and
      # keep JS-rendered content from appearing.
      BROWSER_OWNED_NAVIGATION_HEADER = /\A(sec-fetch-|upgrade-insecure-requests\z)/

      # OpenAPI ScrapeRequest +proxy+: the scrape API chains only plain +http://+ upstreams (credentials allowed).
      PROXY_FORMAT = %r{\Ahttp://}

      # OpenAPI WindowSize required keys (positive integers).
      WINDOW_SIZE_PROPERTIES = %i[width height].freeze

      # HTTPX POST /scrape cap mirroring botasaurus-scrape-api total scrape wall (`SCRAPE_TIMEOUT_SECONDS`).
      SCRAPE_TIMEOUT_SECONDS = Integer(ENV.fetch('BOTASAURUS_SCRAPE_TIMEOUT_SECONDS', 45))
      # Post-boot navigate/wait budget mirrored from scrape-api (`SCRAPE_WORK_TIMEOUT_SECONDS`).
      SCRAPE_WORK_TIMEOUT_SECONDS = Integer(ENV.fetch('BOTASAURUS_SCRAPE_WORK_TIMEOUT_SECONDS', 30))
      # Seconds added to the scrape total for client transport overhead.
      TRANSPORT_BUFFER_SECONDS = 2

      # Published wait clamp floor (`[1, SCRAPE_WORK_TIMEOUT_SECONDS]` in OpenAPI description).
      MIN_WAIT_TIMEOUT_SECONDS = 1
      # Published wait clamp ceiling; YAML values above this are rejected.
      MAX_WAIT_TIMEOUT_SECONDS = SCRAPE_WORK_TIMEOUT_SECONDS
      # OpenAPI wait_timeout_seconds default (omitted from the client payload).
      DEFAULT_WAIT_TIMEOUT_SECONDS = [15, SCRAPE_WORK_TIMEOUT_SECONDS].min

      # OpenAPI max_retries maximum (default 2 is applied upstream when omitted).
      MAX_RETRIES = 3

      # Allowlisted ScrapeDiagnostics keys nested under diagnostics.
      DIAGNOSTICS_KEYS = %w[request_id attempts strategy_used render_ms execution_tier challenge timeout_phase].freeze
      # Allowlisted ChallengeSignal keys nested under diagnostics.challenge.
      CHALLENGE_KEYS = %w[blocked detected marker].freeze

      ##
      # Parsed OpenAPI ScrapeSuccess envelope (HTTP 200).
      class Success
        # Per-body size cap for captured XHR JSON (defense-in-depth vs upstream).
        MAX_XHR_BODY_BYTES = 500_000
        # Aggregate size cap across all captured XHR bodies.
        MAX_XHR_AGGREGATE_BYTES = 2_000_000

        # @param payload [Hash{String => Object}] parsed ScrapeSuccess object
        def initialize(payload:)
          @payload = payload
          html
          diagnostics
        end

        # @return [String] rendered HTML body
        def html
          value = payload['html']
          raise BotasaurusServiceFailed, 'Botasaurus scrape success requires html' unless value.is_a?(String)

          value
        end

        # @return [Hash{String => String}] normalized response headers (null → {})
        def headers
          stringify_headers(payload['headers'])
        end

        # @return [Integer, nil] document status_code when present
        def status
          (payload['status_code'] in Integer => code) ? code : nil
        end

        # @return [String, nil] final URL reported by upstream
        def final_url = payload['final_url']

        # Session credentials: keep out of logs, transport_meta and feed output.
        # @return [Hash{String => String}] cookies earned for the target host (absent or malformed → {})
        def cookies
          raw = payload['cookies']
          return {} unless raw.is_a?(Hash)

          raw.select { |name, value| name.is_a?(String) && value.is_a?(String) }
        end

        # @return [Hash{String => Object}] diagnostics plus success-only metadata_error (frozen)
        def transport_meta
          meta = diagnostics.dup
          error = StringUtil.presence(payload['metadata_error'])
          meta['metadata_error'] = error if error
          meta.freeze
        end

        # @return [Array<Hash{String => Object}>] size-capped XHR/fetch captures (absent → [])
        def xhr_responses
          raw = payload['xhr_responses']
          return [] unless raw.is_a?(Array)

          aggregate_bytes = 0
          raw.filter_map do |entry|
            normalized = normalize_xhr_entry(entry)
            next unless normalized
            next unless (aggregate_bytes = advance_xhr_budget(normalized, aggregate_bytes))

            normalized
          end
        end

        private

        attr_reader :payload

        def diagnostics = BotasaurusContract.diagnostics_from(payload)

        def normalize_xhr_entry(entry)
          return unless entry.is_a?(Hash)

          body = xhr_field(entry, :body)
          return unless StringUtil.present?(body)

          {
            'url' => xhr_field(entry, :url).to_s,
            'body' => body,
            'headers' => stringify_headers(xhr_field(entry, :headers)),
            'status_code' => (xhr_field(entry, :status_code) in Integer => code) ? code : nil
          }
        end

        # @return [Integer, nil] next aggregate byte total when accepted
        def advance_xhr_budget(normalized, aggregate_bytes)
          body_bytes = normalized.fetch('body').bytesize
          return if body_bytes > MAX_XHR_BODY_BYTES
          return if aggregate_bytes + body_bytes > MAX_XHR_AGGREGATE_BYTES

          aggregate_bytes + body_bytes
        end

        def xhr_field(entry, key)
          entry[key.to_s] || entry[key]
        end

        def stringify_headers(raw)
          return {} unless raw.is_a?(Hash) && raw.any?

          raw.transform_keys(&:to_s).transform_values(&:to_s)
        end
      end

      ##
      # Parsed OpenAPI ScrapeError envelope (HTTP 400/403/422/502/504).
      class Error
        # @param payload [Hash{String => Object}] parsed ScrapeError object
        # @param transport_status [Integer] HTTP status returned by Botasaurus
        def initialize(payload:, transport_status:)
          @payload = payload
          @transport_status = transport_status
          error
          error_category
          diagnostics
        end

        # @return [Boolean] true when upstream classified request as challenge blocked
        def challenge_block? = error_category == 'challenge_block'

        # @return [Boolean] true when the scrape envelope reports a timeout
        def timeout?
          transport_status == 504 || error_category == 'timeout'
        end

        # @return [String] normalized challenge error message
        def challenge_message
          [error, challenge_marker].find { StringUtil.present?(_1) } ||
            'Botasaurus challenge block detected.'
        end

        # @return [String, nil] scrape-api timeout stage when present on diagnostics
        def timeout_phase
          value = diagnostics['timeout_phase']
          StringUtil.presence(value)
        end

        # @return [String] actionable upstream failure summary
        def failure_message
          details = ["status=#{transport_status}", "error_category=#{error_category}", "error=#{error}"]
          details << "request_id=#{request_id}" if request_id
          details << "timeout_phase=#{timeout_phase}" if timeout_phase
          "Botasaurus scrape failed (#{details.join(', ')})."
        end

        # @return [Hash{String => Object}] allowlisted diagnostics plus error_category (frozen)
        def transport_meta
          diagnostics.merge('error_category' => error_category).freeze
        end

        private

        attr_reader :payload, :transport_status

        def error
          value = payload['error']
          raise BotasaurusServiceFailed, 'Botasaurus scrape error requires error' unless value.is_a?(String)

          value
        end

        def error_category
          value = payload['error_category']
          return value if ERROR_CATEGORIES.include?(value)

          raise BotasaurusServiceFailed, 'Botasaurus scrape error requires error_category'
        end

        def diagnostics = BotasaurusContract.diagnostics_from(payload)

        def request_id = diagnostics['request_id']

        def challenge_marker
          challenge = diagnostics['challenge']
          challenge.is_a?(Hash) ? challenge['marker'] : nil
        end
      end

      ##
      # @param payload [Hash{String => Object}] scrape envelope
      # @return [Hash{String => Object}] allowlisted diagnostics (frozen)
      # @raise [BotasaurusServiceFailed] when diagnostics or request_id are missing
      def self.diagnostics_from(payload)
        raw = payload['diagnostics']
        raise BotasaurusServiceFailed, 'Botasaurus scrape envelope requires diagnostics' unless raw.is_a?(Hash)
        raise BotasaurusServiceFailed, 'Botasaurus diagnostics require request_id' if raw['request_id'].to_s.empty?

        sliced = raw.slice(*DIAGNOSTICS_KEYS)
        sliced['challenge'] = compact_challenge(sliced['challenge'])
        sliced.compact.freeze
      end

      # @param challenge [Object] diagnostics.challenge value
      # @return [Hash{String => Object}, nil]
      def self.compact_challenge(challenge)
        return unless challenge.is_a?(Hash)

        challenge.slice(*CHALLENGE_KEYS).compact
      end
      private_class_method :compact_challenge

      ##
      # @param url [Html2rss::Url] canonical URL to scrape
      # @param headers [Hash] request headers from context
      # @param options [Hash] validated request.botasaurus options
      # @param stored_cookies [Hash{String => String}] cookies replayed from the cookie store
      # @option options [String] :execution_mode
      # @option options [String] :navigation_mode
      # @option options [Integer] :max_retries
      # @option options [String] :wait_for_selector
      # @option options [Integer] :wait_timeout_seconds
      # @option options [Boolean] :scroll
      # @option options [Boolean] :block_images
      # @option options [Boolean] :block_images_and_css
      # @option options [Boolean] :block_trackers
      # @option options [Boolean] :wait_for_complete_page_load
      # @option options [Boolean] :headless
      # @option options [String] :proxy upstream proxy URL, +http://+ only
      # @option options [String] :user_agent
      # @option options [Hash] :window_size
      # @option options [String] :lang
      # @option options [String] :timezone IANA id (e.g. +Europe/Berlin+); the scrape API validates it
      # @option options [String] :caller free-form label logged by the scrape API (sanitized upstream); no effect on the scrape
      # @option options [Hash] :cookies
      # @option options [Hash] :headers
      def initialize(url:, headers: {}, options: {}, stored_cookies: {})
        @url = url
        @headers = headers
        @options = options
        @stored_cookies = stored_cookies
      end

      # @return [String] omits options and stored cookies (session credentials)
      def inspect = "#<#{self.class} url=#{url}>"

      # Caller +headers+ travel in +payload[:headers]+; configured and stored cookies travel in
      # +payload[:cookies]+, not as a +Cookie+ header.
      # The scrape API applies headers to the target origin only and cookies to the target host only.
      # @return [Hash] payload for POST /scrape (explicit options plus wait cap)
      def request_payload
        payload = { url: url.to_s }.merge(options.slice(*REQUEST_OPTION_KEYS))
        forwarded_headers = merged_headers
        forwarded_headers ? payload[:headers] = forwarded_headers : payload.delete(:headers)
        cap_wait_timeout!(payload)
        merge_cookies!(payload)
        payload
      end

      # @param transport_response [HTTPX::Response] upstream HTTP response
      # @return [Success, Error]
      # @raise [BotasaurusServiceFailed] when payload is not a scrape envelope
      def parse_response(transport_response)
        payload = json_object(transport_response.body.to_s)
        return Success.new(payload:) if transport_response.status == 200

        Error.new(payload:, transport_status: transport_response.status)
      end

      private

      attr_reader :url, :headers, :options, :stored_cookies

      def json_object(body)
        payload = JSON.parse(body)
        return payload if payload.is_a?(Hash)

        raise BotasaurusServiceFailed, 'Botasaurus response must be a JSON object'
      rescue JSON::ParserError => error
        raise BotasaurusServiceFailed, "Botasaurus response JSON parse failed: #{error.message}"
      end

      # Config headers overlaid by +request.botasaurus.headers+, minus browser-owned navigation headers.
      # @return [Hash{String => String}, nil] nil when nothing remains
      def merged_headers
        explicit = options[:headers] || {}
        base = headers.is_a?(Hash) ? headers : {}
        merged = base.merge(explicit).transform_keys(&:to_s).compact
        merged.reject! { |name, _| name.downcase.match?(BROWSER_OWNED_NAVIGATION_HEADER) }
        merged unless merged.empty?
      end

      # Stored cookies are replayed in every execution_mode; cookies from the feed config win.
      def merge_cookies!(payload)
        configured = (options[:cookies] || {}).transform_keys(&:to_s)
        merged = stored_cookies.merge(configured)
        merged.any? ? payload[:cookies] = merged : payload.delete(:cookies)
      end

      def cap_wait_timeout!(payload)
        wait = payload[:wait_timeout_seconds]
        return unless wait

        payload[:wait_timeout_seconds] = [wait, MAX_WAIT_TIMEOUT_SECONDS].min
      end
    end
  end
end
