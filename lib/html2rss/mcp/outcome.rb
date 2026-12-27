# frozen_string_literal: true

module Html2rss
  module MCP
    Outcome = Data.define(:ok, :next_step, :guidance, :payload)

    ##
    # Typed MCP tool result. Owns next-step policy; guidance copy lives in
    # {Playbook}.
    class Outcome # rubocop:disable Metrics/ClassLength -- next-step policy + factories stay co-located
      # Raised when an outcome is built with a wrong-typed next step or payload.
      class InvalidError < Html2rss::ContractError; end

      # Surface categories no strategy can turn into articles; the surface's own message says what to target instead.
      UNREADABLE_SURFACES = %w[unsupported_surface high_entropy_surface].freeze

      # Ceiling hints per verb: only capture accepts +max_requests+.
      SCRAPE_PAGES_HINT = 'lower max_pages, or use the CLI with --max-requests to reach more pages'
      CAPTURE_PAGES_HINT = 'raise max_requests to reach more pages'
      private_constant :SCRAPE_PAGES_HINT, :CAPTURE_PAGES_HINT

      # Attempt kinds that never fetched the page: the service was down or Botasaurus was not configured.
      BOTASAURUS_NOT_RUN_KINDS = %i[scraper_unavailable environment].map { |kind| ErrorKind[kind].name.to_s }.freeze
      private_constant :BOTASAURUS_NOT_RUN_KINDS

      NextStep = Data.define(:name, :guidance)

      ##
      # Closed set of agent next actions. Names are owned by {Playbook::GUIDANCE}.
      class NextStep
        # Frozen name → instance table built from {Playbook::GUIDANCE}.
        ALL = Playbook::GUIDANCE.to_h { |name, guidance| [name, new(name:, guidance:)] }.freeze
        private_class_method :new

        class << self
          undef [] # drop Data's own .[] first, or redefining it warns

          ##
          # @param name [Symbol, String]
          # @return [NextStep]
          def [](name) = ALL.fetch(name.to_sym) { raise InvalidOption, "unknown next_step: #{name.inspect}" }
        end
      end

      ##
      # @param ok [Boolean]
      # @param next_step [NextStep]
      # @param guidance [String]
      # @param payload [Hash]
      def initialize(ok:, next_step:, guidance:, payload:) # rubocop:disable Naming/MethodParameterName -- +ok+ is the envelope field
        raise InvalidError, 'next_step must be a NextStep' unless next_step.is_a?(NextStep)
        raise InvalidError, 'payload must be a Hash' unless payload.is_a?(Hash)

        super(ok: !!ok, next_step:, guidance: guidance.to_s.freeze, payload: payload.dup.freeze)
      end

      ##
      # @return [Hash{Symbol => Object}] envelope for {Contract.response}
      def to_h
        { ok:, next_step: next_step.name.to_s, guidance:, payload: }
      end

      class << self
        ##
        # @param items [Array]
        # @param requested_strategy [String, Symbol]
        # @param channel_title [String, nil]
        # @param botasaurus_configured [Boolean]
        # @option wire [String] :scrape_url required; the page the items were extracted from
        # @option wire [Hash] :admission_drops Cleanup reason counts
        # @option wire [Hash] :entry_resolution diagnostics, when entry resolution was applied
        #   or kept the entry (+no_in_scope_winner+)
        # @return [Outcome]
        def scrape(items:, requested_strategy:, channel_title:, botasaurus_configured:, **wire)
          next_step, reason = scrape_decision(items.empty?, requested_strategy, botasaurus_configured)
          guidance = pages_guidance(Playbook.guidance(next_step, reason), items.size, SCRAPE_PAGES_HINT,
                                    wire.slice(:pages_read, :max_pages, :limit))
          payload = scrape_payload(items:, requested_strategy:, channel_title:, wire:)
          new(ok: true, next_step:, guidance:, payload:)
        end

        ##
        # @param report [Curation::Inspect::Report]
        # @param botasaurus_configured [Boolean]
        # @return [Outcome]
        def inspect_report(report:, botasaurus_configured:)
          next_step, reason = inspect_decision(report, botasaurus_configured)
          new(ok: true, next_step:, guidance: Playbook.guidance(next_step, reason), payload: report.to_wire_h)
        end

        ##
        # @param result [Html2rss::Curation::Recon::Result]
        # @return [Outcome]
        def recon(result:)
          next_step = recon_next_step(result.verdict)
          guidance = Playbook.recon_guidance(result, next_step)
          new(ok: true, next_step:, guidance:, payload: result.to_h)
        end

        ##
        # @param result [Html2rss::Curation::Capture::CaptureResult]
        # @param requested_strategy [String, Symbol]
        # @param id_supplied [Boolean] whether the caller passed +id+ (the default-id hint is then moot)
        # @option pages [Integer, nil] :max_pages the requested page count
        # @option pages [Integer, nil] :limit the requested article cap (default {AutoSource::DEFAULT_LIMIT})
        # @return [Outcome]
        def capture(result:, requested_strategy:, id_supplied: false, **pages)
          next_step, reason = capture_decision(articles_count: result.articles_count,
                                               has_selectors: result.has_selectors || auto_source_draft?(result),
                                               native_feed: result.native_feed)
          base = capture_guidance(result, next_step, reason, id_supplied)
          guidance = pages_guidance(base, result.articles_count, CAPTURE_PAGES_HINT,
                                    pages.merge(pages_read: result.pages_read))
          new(ok: true, next_step:, guidance:, payload: capture_payload(result, requested_strategy))
        end

        ##
        # @param report [Html2rss::Config::ValidationReport]
        # @return [Outcome]
        def validate(report:)
          ok = report.success?
          next_step = ok ? NextStep[:test] : NextStep[:validate]
          payload = ok ? {} : { issues: report.issues.map(&:to_h) }
          new(ok:, next_step:, guidance: Playbook.guidance(next_step), payload:)
        end

        ##
        # @param test_result [Html2rss::Curation::Test::Result]
        # @return [Outcome]
        def test(test_result)
          next_step, reason = test_decision(test_result)
          new(
            ok: test_result.success,
            next_step:,
            guidance: outline_guidance(test_guidance(test_result, next_step, reason), test_result.to_h),
            payload: test_result.to_h
          )
        end

        ##
        # @param batch_result [Html2rss::Curation::Batch::BatchResult]
        # @return [Outcome]
        def batch_scrape(batch_result)
          batch(batch_result, NextStep[:scrape]) { |row, error| failed_row(row, error, tool: 'scrape') }
        end

        ##
        # @param batch_result [Html2rss::Curation::Batch::BatchResult]
        # @param botasaurus_configured [Boolean]
        # @return [Outcome]
        def batch_inspect(batch_result, botasaurus_configured:)
          batch(batch_result, NextStep[:inspect]) do |row, error|
            next failed_row(row, error, tool: 'inspect') if error

            report = Curation::Inspect::Report.new(data: row)
            row.merge(next_step: inspect_decision(report, botasaurus_configured).first.name.to_s)
          end
        end

        ##
        # @param batch_result [Html2rss::Curation::Batch::BatchResult]
        # @return [Outcome]
        def batch_recon(batch_result)
          batch(batch_result, NextStep[:recon]) do |row, error|
            next failed_row(row, error, tool: 'recon') if error

            row.merge(next_step: recon_next_step(Curation::Recon::Verdict[row.fetch(:verdict)]).name.to_s)
          end
        end

        ##
        # @param rss [String]
        # @param item_count [Integer]
        # @param empty [Boolean] {FeedResult#empty?} (ship gate); defaults to zero items
        # @param quality_report [Hash, nil] optional ship-quality audit summary
        # @param saved [Hash, nil] the feeds directory entry wire hash, when the feed was saved
        # @return [Outcome]
        def apply(rss:, item_count:, empty: item_count.zero?, quality_report: nil, saved: nil)
          ok = !empty
          next_step, reason = ok ? [NextStep[:done]] : [NextStep[:validate], :apply_empty]
          guidance = saved && ok ? Playbook::SAVED_GUIDANCE : Playbook.guidance(next_step, reason)
          payload = { rss:, item_count: }
          payload[:quality_report] = quality_report if quality_report
          payload[:saved] = saved if saved
          new(ok:, next_step:, guidance:, payload:)
        end

        ##
        # @param entries [Array<FeedsDirectory::Entry>]
        # @return [Outcome]
        def feeds(entries:)
          new(ok: true, next_step: NextStep[:done], guidance: Playbook.guidance(NextStep[:done]),
              payload: { feeds: entries.map(&:to_h), total: entries.size })
        end

        ##
        # @param entry [FeedsDirectory::Entry] the removed feed
        # @return [Outcome]
        def remove(entry:)
          new(ok: true, next_step: NextStep[:done], guidance: Playbook.guidance(NextStep[:done]),
              payload: { removed: entry.to_h })
        end

        ##
        # @param error [Exception]
        # @param url [String, nil] the single input URL of the failed tool call, when it took one
        # @param tool [String, nil] name of the tool that failed; an error never sends the agent back to that same call
        # @return [Outcome]
        def from_error(error, url: nil, tool: nil)
          next_step = next_step_for_error(error, tool)
          payload = error_payload(error, url)
          guidance = outline_guidance(error_guidance(next_step, error, payload, tool), payload)
          new(ok: false, next_step:, guidance:, payload:)
        end

        private

        # Top level: all rows ok is done, some failed says so and sends the agent to each row's next_step, none ok
        # keeps the verb's own failure step. +row_block+ decorates one row (given the row and its exception, if any).
        def batch(batch_result, failure_step)
          errors = batch_result.errors
          rows = batch_result.results.each_with_index.map { |row, index| yield(row, errors[index]) }
          step = batch_result.successful.positive? ? NextStep[:done] : failure_step
          new(ok: true, next_step: step, guidance: batch_guidance(batch_result, step),
              payload: batch_result.to_h.merge(results: rows))
        end

        def batch_guidance(batch_result, step)
          failed = batch_result.total - batch_result.successful
          return step.guidance if failed.zero? || batch_result.successful.zero?

          "#{step.guidance} #{failed} of #{batch_result.total} URLs failed: read each failed row's next_step."
        end

        # A failed row is the single-URL error envelope, flattened: same fields, same next_step as a single call
        # to +tool+ that raised it.
        def failed_row(row, error, tool: nil)
          return row unless error

          failure = from_error(error, tool:)
          row.merge(failure.payload, next_step: failure.next_step.name.to_s)
        end

        # Empty scrape: when Botasaurus is configured an auto or botasaurus run has tried every strategy, so there is
        # nothing left to call; otherwise inspect says what the page is.
        def scrape_decision(empty, requested_strategy, botasaurus_configured)
          return [NextStep[:done]] unless empty
          return [NextStep[:stop], :browser_exhausted] if botasaurus_configured && requested_strategy.to_s != 'default'

          [NextStep[:inspect]]
        end

        # A page ceiling hit is not silent: fewer pages than requested, with the limit unmet, names payload.pages_read.
        def pages_guidance(base, count, hint, pages)
          pages_read, max_pages, limit = pages.values_at(:pages_read, :max_pages, :limit)
          return base unless pages_read&.positive? && max_pages && pages_read < max_pages
          return base if count >= (limit || AutoSource::DEFAULT_LIMIT)

          "#{base} Read #{pages_read} of #{max_pages} requested pages (payload.pages_read): the listing ended or " \
            "the request budget ran out; #{hint}."
        end

        def outline_guidance(guidance, payload)
          payload.key?(:dom_outline) ? "#{guidance} #{Playbook::OUTLINE_GUIDANCE}" : guidance
        end

        def scrape_payload(items:, requested_strategy:, channel_title:, wire:)
          {
            items:, total: items.size, requested_strategy: requested_strategy.to_s, channel_title:,
            scrape_url: wire.fetch(:scrape_url), **wire.slice(:entry_resolution),
            **wire.slice(:pages_read).select { |_, pages| pages&.positive? },
            **wire.slice(:admission_drops).reject { |_, drops| drops.empty? }
          }
        end

        # Inspect never sends the agent back to scrape unless its own facts say a retry could differ: a JS shell or
        # blocked page that Botasaurus has not been tried on. Every other empty page ends in capture or stop.
        def inspect_decision(report, botasaurus_configured)
          return [NextStep[:recon]] if report.alternate_feeds?
          return [NextStep[:capture]] if report.articles_count.positive?

          empty_inspect_decision(report.data, botasaurus_configured)
        end

        def empty_inspect_decision(data, botasaurus_configured)
          return [NextStep[:stop], :not_html] unless data[:html_response]
          return browser_decision(data, botasaurus_configured) if browser_surface?(data)
          return [NextStep[:stop], :unreadable_surface] if UNREADABLE_SURFACES.include?(data[:surface_category].to_s)

          [NextStep[:capture], :static_empty]
        end

        def browser_surface?(data)
          data[:likely_js_shell] || data[:blocked_surface] || data[:surface_category].to_s == 'blocked_surface'
        end

        def browser_decision(data, botasaurus_configured)
          return [NextStep[:stop], :browser_exhausted] if data[:strategy].to_s == 'botasaurus'
          return [NextStep[:scrape], :js_shell] if botasaurus_configured

          [NextStep[:read_runtime], :browser_missing]
        end

        def recon_next_step(verdict)
          return NextStep[:done] if verdict.defer?
          return NextStep[:capture] if verdict.build?

          NextStep[:scrape]
        end

        # An auto_source draft carries no selectors, yet tests and applies as is.
        def auto_source_draft?(result)
          result.config.key?(:auto_source) && !result.config.key?(:selectors)
        end

        def capture_decision(articles_count:, has_selectors:, native_feed:)
          return [NextStep[:done]] if native_feed
          return [NextStep[:test]] if articles_count.positive? && has_selectors
          return [NextStep[:scrape], :capture_scrape_only] if articles_count.positive?

          [NextStep[:stop], :capture_unusable]
        end

        def test_decision(test_result)
          return [NextStep[:validate], :mostly_dropped_without_url] if mostly_dropped_without_url?(test_result)
          return [NextStep[:apply]] if test_result.success
          return [NextStep[:validate]] if test_result.failure_kind&.schema?

          error = test_result.error
          return [NextStep[:validate], :test_failed] if error.nil? || error.is_a?(NoItemsError)

          error_decision(error)
        end

        # A passing test whose selector matches mostly lost their URL: the items selector is too broad, so the
        # passing items are not the feed the config intends.
        def mostly_dropped_without_url?(test_result)
          test_result.success && test_result.quality_report&.mostly_dropped_without_url?
        end

        # An error that is not a plain extraction failure routes as it would on its own (the same step as
        # {.from_error}): a failed fetch is not a config fault.
        def error_decision(error)
          step = classified_error_step(error)
          [step, error_reason(step, error)]
        end

        def error_reason(step, error)
          case step.name
          when :read_runtime then (:scraper_unavailable if scraper_unavailable?(error))
          when :inspect then :transport_failed
          when :validate then :test_failed
          end
        end

        # An unreachable service has one fixed guidance; its error message adds nothing.
        def test_guidance(test_result, next_step, reason)
          return Playbook::SCRAPER_UNAVAILABLE_GUIDANCE if reason == :scraper_unavailable

          step = test_step_guidance(test_result, next_step, reason)
          base = test_result.success || test_result.error_message.nil? ? step : "#{test_result.error_message} #{step}"
          report = test_result.quality_report
          return base if report.nil?

          warnings = " Review payload.quality_report warnings: #{report.warnings.join(', ')}." if report.warnings.any?
          "#{base}#{warnings}#{dropped_without_url_hint(report)}#{excluded_items_hint(report)}"
        end

        # A config error or exhausted budget raised during the run is repaired as it would be on the error path.
        def test_step_guidance(test_result, next_step, reason)
          error = test_result.error
          return Playbook.guidance(next_step, reason) unless reason == :test_failed && input_error?(error)

          validate_guidance(next_step, error, test_result.to_h, 'test')
        end

        def excluded_items_hint(report)
          return unless report.emptied_by_exclusion?

          ' Every item was excluded: check payload.quality_report metrics.excluded_items and relax ' \
            'selectors.items.exclude or filters.exclude.'
        end

        def dropped_without_url_hint(report)
          return unless report.dropped_without_url?

          " Selector matches dropped for having no URL: #{report.metrics.fetch(:dropped_without_url)}. " \
            'Narrow selectors.items to the article nodes or fix the selectors.url selector ' \
            '(it must match a link on each item).'
        end

        def capture_guidance(result, next_step, reason, id_supplied)
          base = Playbook.guidance(next_step, reason)
          id = result.config.dig(:registry, :id)
          return base if id_supplied || !id || !query_url?(result.config.dig(:channel, :url))

          "#{base} The URL has a query string that payload.registry_id (#{id}) drops: pass `id` to capture " \
            'when another feed from this site shares that path.'
        end

        def query_url?(url)
          !URI::RFC3986_PARSER.parse(url.to_s).query.to_s.empty?
        rescue URI::InvalidURIError
          false
        end

        def capture_payload(result, requested_strategy)
          {
            yaml: result.yaml, articles_count: result.articles_count, has_selectors: result.has_selectors,
            channel_title: result.channel_title, requested_strategy: requested_strategy.to_s,
            **optional_capture_fields(result)
          }
        end

        def optional_capture_fields(result)
          {
            registry_id: result.config.dig(:registry, :id),
            pages_read: (result.pages_read if result.pages_read.positive?),
            admission_drops: (result.admission_drops if result.admission_drops.any?),
            **capture_wire_strings(result)
          }.compact
        end

        def capture_wire_strings(result)
          { native_feed: result.native_feed&.to_s, suggested_channel_url: result.suggested_channel_url&.to_s,
            segment_strategy: result.segment_strategy&.to_s, selected_strategy: result.selected_strategy&.to_s }
        end

        def error_payload(error, url)
          payload = { class: error.class.name, message: error.message }
          payload.merge!(kind: error.kind, **error.diagnostics) if error.is_a?(Error)
          payload[:url] = url if url
          payload
        end

        def error_guidance(next_step, error, payload, tool)
          specific = FeedsDirectoryErrors.guidance(error, tool)
          return specific if specific

          case next_step.name
          when :inspect then inspect_guidance(error)
          when :stop then stop_guidance(next_step)
          when :read_runtime then runtime_guidance(error, next_step)
          when :validate then validate_guidance(next_step, error, payload, tool)
          end
        end

        def validate_guidance(next_step, error, payload, tool)
          lead = if tool.nil? || Contract.config_tools.include?(tool)
                   "#{next_step.guidance} #{config_error_guidance(payload)}"
                 else
                   Playbook.input_error_guidance(tool)
                 end
          retry_url = Playbook::ERROR_RETRY_URL_GUIDANCE if payload.key?(:retry_url)
          budget = Playbook::ERROR_BUDGET_GUIDANCE if error.is_a?(RequestService::RequestBudgetExceeded)
          [lead, retry_url, budget].compact.join(' ')
        end

        def runtime_guidance(error, next_step)
          scraper_unavailable?(error) ? Playbook::SCRAPER_UNAVAILABLE_GUIDANCE : next_step.guidance
        end

        def stop_guidance(next_step)
          [next_step.guidance, Playbook::ERROR_STOP_GUIDANCE].join(' ')
        end

        # A timeout where every attempted strategy timed out: repeating the request is unlikely to help.
        def inspect_guidance(error)
          attempts = error.kind == :timeout ? error.attempts.to_a : []
          timed_out = attempts.any? && attempts.all? { _1[:error_kind] == :timeout }
          timed_out ? Playbook::ERROR_TIMEOUT_GUIDANCE : Playbook::ERROR_INSPECT_GUIDANCE
        end

        # Terminal: an internal bug, an extraction nothing can read, or a deterministic request policy rejection that
        # inspect would hit again. A ConfigError is repairable (validate) and an unreachable service is not terminal.
        def terminal_error?(error)
          return true unless error.is_a?(Error)
          return true if exhausted_extraction?(error)

          # A temporary lookup failure is in the list only to skip the browser fallback; repeating it may succeed.
          !error.retryable? && FeedPipeline::AutoStrategy::NON_RETRYABLE_ERRORS.any? { |klass| error.is_a?(klass) }
        end

        # An empty extraction that no strategy can read, or one where Botasaurus already ran: inspect finds nothing new.
        def exhausted_extraction?(error)
          return false unless error.is_a?(NoItemsError)

          UNREADABLE_SURFACES.include?(error.surface_category.to_s) || error.attempts.any? { botasaurus_ran?(_1) }
        end

        # An unreachable or unconfigured service never fetched the page, so its attempt is not a Botasaurus run.
        def botasaurus_ran?(attempt)
          attempt[:strategy].to_s == 'botasaurus' && !BOTASAURUS_NOT_RUN_KINDS.include?(attempt[:error_kind].to_s)
        end

        def scraper_unavailable?(error) = error.is_a?(Error) && error.kind == :scraper_unavailable

        def next_step_for_error(error, tool)
          step = classified_error_step(error)
          step.name.to_s == tool && step.name != :validate ? NextStep[:stop] : step
        end

        def classified_error_step(error)
          return NextStep[:read_runtime] if runtime_fix?(error)
          return NextStep[:validate] if input_error?(error)

          terminal_error?(error) ? NextStep[:stop] : NextStep[:inspect]
        end

        # A test names its message as +error_message+; an error envelope as +message+.
        def config_error_guidance(payload)
          Playbook.config_guidance(message_key: payload.key?(:message) ? 'message' : 'error_message')
        end

        # The caller can repair it by changing the input: a config error, or a request budget its +max_requests+ raises.
        def input_error?(error) = error.is_a?(ConfigError) || error.is_a?(RequestService::RequestBudgetExceeded)

        # Only the operator can repair it: the environment, an unreachable service or a corrupt feeds manifest.
        def runtime_fix?(error)
          error.is_a?(Registry::InvalidManifest) || (error.is_a?(Error) && error.kind == :environment) ||
            scraper_unavailable?(error)
        end
      end
    end
  end
end
