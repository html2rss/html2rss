# frozen_string_literal: true

module Html2rss
  module Curation
    ##
    # Diagnostic inspect path (not Capture or Recon ownership). Fetches via {.probe},
    # then adds scraper/XHR diagnostics for curation inspect surfaces.
    module Inspect # rubocop:disable Metrics/ModuleLength -- diagnostic wire fields stay co-located
      Report = Data.define(:data, :failure)

      ##
      # Typed diagnostic report for inspect wire payloads and Outcome policy. +failure+ is the exception behind
      # an error report (never on the wire), so callers can classify it.
      class Report
        # @param data [Hash{Symbol => Object}] wire fields
        # @param failure [Html2rss::Error, nil] the exception an error report stands for
        def initialize(data:, failure: nil) = super

        ##
        # @return [Boolean]
        def alternate_feeds?
          Array(data[:alternate_feeds]).any?
        end

        ##
        # @return [Integer]
        def articles_count
          data[:articles_count].to_i
        end

        ##
        # @return [Hash{Symbol => Object}]
        def to_wire_h
          data
        end
      end

      # Minimum HTML body size to treat zero-article weak surfaces as likely JS shells.
      JS_SHELL_MIN_BODY_BYTES = 8_192
      private_constant :JS_SHELL_MIN_BODY_BYTES

      ##
      # @param url [String]
      # @param strategy [String, Symbol]
      # @param deep [Boolean] when true and strategy is auto, one Botasaurus hop if configured
      # @param request [Hash, nil] config +request+ hash (e.g. botasaurus options)
      # @param max_redirects [Integer, nil] redirect limit override
      # @param max_requests [Integer, nil] request budget override
      # @return [Report]
      def self.call(url:, strategy: :auto, deep: false, request: nil, max_redirects: nil, max_requests: nil) # rubocop:disable Metrics/ParameterLists
        probe = PageProbe.probe(url, strategy: resolve_inspect_strategy(strategy, deep:), request:, max_redirects:,
                                     max_requests:)
        recon = probe.result
        response = probe.response

        Report.new(data: build_data(probe, recon, response))
      end

      ##
      # Runs diagnostic inspect across URLs with per-URL error isolation.
      #
      # @param urls [Enumerable<String>]
      # @param strategy [Symbol, String]
      # @param concurrency [Integer]
      # @option options [Hash, nil] :request, :max_redirects, :max_requests see {.call}
      # @return [Array<Report>]
      def self.batch(urls:, strategy: :auto, concurrency: Batch::DEFAULT_CONCURRENCY, **options)
        Batch.map(Array(urls), concurrency:) do |url|
          call(url:, strategy:, **options)
        rescue Html2rss::Error => error
          error_report(url, error)
        end
      end

      ##
      # @param response [Html2rss::RequestService::Response]
      # @return [Hash] redacted XHR capture diagnostics (no query strings)
      def self.xhr_capture_info(response)
        captured = response.captured_responses
        {
          count: captured.size,
          sample_endpoints: captured.first(5).filter_map do |entry|
            RequestService::Response.redacted_endpoint(entry)
          end,
          candidate_articles: captured.any? { |entry| xhr_candidate_articles?(entry) }
        }
      end

      ##
      # @param entry [Hash] captured response hash
      # @return [Boolean]
      def self.xhr_candidate_articles?(entry)
        body = entry['body'] || entry[:body]
        return false unless body.is_a?(String)

        document = JSON.parse(body, symbolize_names: true)
        AutoSource::Scraper::JsonState::CandidateDetector.candidate_array?(document)
      rescue JSON::ParserError
        false
      end

      ##
      # @param parsed [Object] parsed response body
      # @return [Array<String>, Hash]
      def self.scraper_info(parsed)
        return { error: 'Response is not HTML' } unless parsed.is_a?(Nokogiri::HTML5::Document)

        begin
          Html2rss::AutoSource::Scraper.from(parsed).map(&:name)
        rescue Html2rss::NoItemsError => error
          { none_found: error.surface_category.to_s }
        end
      end

      class << self
        private

        def build_data(probe, recon, response)
          data = recon.to_h.merge(
            strategy: probe.strategy,
            scraper_eligibility: scraper_info(safe_parsed_body(response)),
            html_present: html_present?(recon, response),
            likely_js_shell: likely_js_shell?(recon, response),
            redirect_summary: redirect_summary(recon)
          )
          data[:xhr_capture] = xhr_capture_info(response) if probe.strategy == :botasaurus
          log_js_shell(data, response.body&.bytesize.to_i) if data[:likely_js_shell]
          data
        end

        def resolve_inspect_strategy(strategy, deep:)
          name = (strategy || :auto).to_sym
          return :botasaurus if deep && name == :auto && RequestService.botasaurus_configured?

          name
        end

        def html_present?(recon, response)
          recon.html_response && !response.body.to_s.empty?
        end

        def likely_js_shell?(recon, response)
          return false unless html_present?(recon, response)
          return false if recon.articles_count.positive?
          return false if recon.blocked_surface || recon.surface_category == :blocked_surface

          return true if recon.surface_category == :app_shell

          response.body.bytesize >= JS_SHELL_MIN_BODY_BYTES &&
            AutoSource::SurfaceCategory[recon.surface_category].weak?
        end

        def redirect_summary(recon)
          {
            requested_url: recon.requested_url,
            final_url: recon.final_url,
            status: recon.status,
            scheme_downgrade: recon.scheme_downgrade
          }
        end

        def log_js_shell(data, body_bytesize)
          Log.debug(
            "Diagnostics js_shell: bytesize=#{body_bytesize} surface_category=#{data[:surface_category]}"
          )
        end

        def safe_parsed_body(response)
          return unless response.html_response?

          response.parsed_body
        rescue RequestService::UnsupportedResponseContentType
          nil
        end

        def error_report(url, error) # rubocop:disable Metrics/MethodLength -- error hash mirrors success report shape
          Report.new(
            data: {
              requested_url: url.to_s,
              final_url: url.to_s,
              status: nil,
              scheme_downgrade: false,
              alternate_feeds: [],
              surface_category: :unsupported_surface,
              articles_count: 0,
              html_response: false,
              content_type: nil,
              strategy: nil,
              scraper_eligibility: { error: "#{error.class} - #{error.message}" }
            },
            failure: error
          )
        end
      end
    end
  end
end
