# frozen_string_literal: true

module Html2rss
  module Curation
    ##
    # Service that runs schema validation and live feed extraction on a configuration,
    # enforcing minimum item thresholds and capturing sample output.
    module Test # rubocop:disable Metrics/ModuleLength -- Result + FailureKind nest with owner
      FailureKind = Data.define(:name)

      ##
      # Closed failure classification for a failed test run.
      class FailureKind
        # Frozen name → instance table.
        ALL = %i[schema execution min_items quality].to_h { |name| [name, new(name:)] }.freeze
        private_class_method :new

        class << self
          undef [] # drop Data's own .[] first, or redefining it warns

          ##
          # @param name [Symbol, String]
          # @return [FailureKind]
          def [](name) = ALL.fetch(name.to_sym) { raise InvalidOption, "unknown failure kind: #{name.inspect}" }
        end

        ##
        # @return [Boolean]
        def schema? = name == :schema

        ##
        # @return [Symbol]
        def to_sym = name

        ##
        # @return [String]
        def to_s = name.to_s
      end

      QualityReport = Data.define(:warnings, :metrics, :native_feed, :defer_reason, :suggestions, :rating_reasons)

      ##
      # Ship-quality audit summary for a configuration test (warn-only).
      class QualityReport
        ##
        # @param audit [Quality::Audit]
        # @param native_feed [String, nil]
        # @param rating_reasons [Array<Symbol>, nil] why the feed is poor ({Quality.rating_reasons}); +nil+ when the
        #   feed is not rated (a hand-written selector config)
        # @return [QualityReport]
        def self.from_audit(audit, native_feed: nil, rating_reasons: nil)
          report_warnings = audit.warnings.dup
          defer_reason = nil
          if native_feed
            report_warnings << :native_feed_present unless report_warnings.include?(:native_feed_present)
            defer_reason = :native_feed
          end
          new(warnings: report_warnings.freeze, metrics: audit.metrics, native_feed:, defer_reason:,
              rating_reasons:)
        end

        ##
        # @param warnings [Array<Symbol>]
        # @param metrics [Hash{Symbol => Object}]
        # @param native_feed [String, nil]
        # @param defer_reason [Symbol, nil]
        # @param suggestions [Hash{Symbol => Array<Hash>}] page-evidenced fixes from {SelectorSuggestions}
        # @param rating_reasons [Array<Symbol>, nil] set once by {Quality.report_for}; empty is ok, +nil+ is not rated
        def initialize(warnings:, metrics:, native_feed:, defer_reason:, suggestions: {}, rating_reasons: nil) # rubocop:disable Metrics/ParameterLists -- Data members
          super
        end

        ##
        # A copy carrying more warnings (each once, in order) and metrics.
        #
        # @param added_warnings [Array<Symbol>]
        # @param added_metrics [Hash{Symbol => Object}] merged over the current metrics
        # @param added_suggestions [Hash{Symbol => Array<Hash>}] merged over the current suggestions
        # @return [QualityReport]
        def amend(added_warnings, added_metrics, added_suggestions: {})
          with(warnings: (warnings + added_warnings).uniq.freeze, metrics: metrics.merge(added_metrics),
               suggestions: suggestions.merge(added_suggestions))
        end

        ##
        # @return [Array<Symbol>] the strict-quality thresholds the metrics breach ({Quality.failure_reasons})
        def failure_reasons = Quality.failure_reasons(metrics)

        ##
        # @return [String, nil] +poor+ or +ok+ for an automatic feed ({Quality.rating_reasons}); +nil+ when not rated
        def rating = rating_reasons && (rating_reasons.empty? ? 'ok' : 'poor')

        ##
        # @return [Boolean] whether selector matches were dropped for having no URL
        def dropped_without_url? = metrics.key?(:dropped_without_url)

        ##
        # @return [Boolean] whether more selector matches were dropped for having no URL than items rendered
        def mostly_dropped_without_url?
          dropped_without_url? && metrics.fetch(:dropped_without_url) > metrics.fetch(:item_count)
        end

        ##
        # @return [Boolean] whether exclusions dropped items and none is left (+excluded_items+ exists only when > 0)
        def emptied_by_exclusion? = metrics.key?(:excluded_items) && metrics.fetch(:item_count).zero?

        ##
        # Wire shape: +warnings+ stay codes; +suggestions+ maps a warning code to candidate fixes, each
        # +{ patch:, summary: }+ with a config fragment that clears it ({EnhanceAudit.suggestions} from the metrics,
        # {SelectorSuggestions} from the page); the key is present only when some warning has a fix.
        # +rating+ (+poor+ or +ok+) and +rating_reasons+ appear only for an automatic feed, never for a
        # hand-written selector config.
        #
        # @return [Hash{Symbol => Object}]
        def to_h
          fixes = EnhanceAudit.suggestions(warnings, metrics[:enhance_gains]).merge(suggestions)
          {
            warnings: warnings.map(&:to_s),
            **rating_wire,
            metrics:,
            **(native_feed ? { native_feed:, defer_reason: defer_reason.to_s } : {}),
            **(fixes.empty? ? {} : { suggestions: fixes })
          }
        end

        private

        def rating_wire = rating ? { rating:, rating_reasons: rating_reasons.map(&:to_s) } : {}
      end

      Result = Data.define(
        :success,
        :item_count,
        :sample_items,
        :items,
        :channel_title,
        :channel_url,
        :strategy_used,
        :duration_seconds,
        :validation_issues,
        :error_message,
        :failure_kind,
        :rss,
        :quality_report,
        :enhance_compare,
        :response_body,
        :dom_outline,
        :error,
        :feed_result
      )

      ##
      # Immutable outcome of a configuration test. Success carries +rss+ XML from the
      # first live extraction; failures carry a typed {FailureKind}, and an +:execution+ failure also
      # carries the raised {Html2rss::Error} in +error+ so callers branch on its class or {Error#kind}.
      # +response_body+, +error+ and +feed_result+ are for in-process readers and stay off {#to_h}, which
      # carries +error_kind+ instead.
      class Result
        ##
        # @param success [Boolean]
        # @param item_count [Integer]
        # @param sample_items [Array<Hash>]
        # @param items [Array<Hash>] up to +sample_limit+ items (title, url, published_at, description, image,
        #   categories) built from extracted articles regardless of the quality gate
        # @param channel_title [String, nil]
        # @param channel_url [String, nil]
        # @param strategy_used [Symbol, nil]
        # @param duration_seconds [Float]
        # @param validation_issues [Array<Html2rss::Config::ValidationIssue>, nil]
        # @param error_message [String, nil]
        # @param failure_kind [FailureKind, nil]
        # @param rss [String, nil]
        # @param quality_report [QualityReport, nil]
        # @param enhance_compare [Hash, nil]
        # @param response_body [String, nil] fetched page HTML copied from the pipeline response
        # @param dom_outline [Array<Hash>] {DomOutline} of the page; empty unless the run rendered zero items or
        #   its rescued error carried one ({NoItemsError#dom_outline})
        # @param error [Html2rss::Error, nil] the error an +:execution+ failure rescued; nil otherwise
        # @param feed_result [Html2rss::FeedResult, nil] the scrape behind +rss+, set exactly when +rss+ is (the run
        #   passed its gates), so one extraction yields both the report and a servable, Marshal-cacheable feed
        def initialize(success:, item_count:, sample_items:, channel_title:, channel_url:, # rubocop:disable Metrics/ParameterLists
                       strategy_used:, duration_seconds:, validation_issues:, error_message:,
                       failure_kind:, rss:, items: [], quality_report: nil, enhance_compare: nil, response_body: nil,
                       dom_outline: [], error: nil, feed_result: nil)
          super
        end

        ##
        # @return [Hash{Symbol => Object}] public test hash; in-process readers (+feed_result+ too) stay off it
        def to_h # rubocop:disable Metrics/MethodLength, Metrics/AbcSize -- wire serialization omits response_body
          {
            success:,
            item_count:,
            sample_items:,
            items:,
            channel_title:,
            channel_url:,
            strategy_used:,
            duration_seconds:,
            validation_issues: validation_issues&.map(&:to_h),
            error_message:,
            failure_kind: failure_kind&.to_sym,
            error_kind: error&.kind,
            rss:,
            quality_report: quality_report&.to_h,
            enhance_compare:,
            dom_outline: (dom_outline unless dom_outline.empty?)
          }.compact
        end
      end

      # The timed run's products, handed to {Test.build_test_result}.
      Measured = Data.define(:feed_result, :rss_doc, :duration, :quality_report, :enhance_compare)
      private_constant :Measured

      Options = Data.define(:min_items, :strict_quality, :compare_enhance, :sample_limit, :probe_native_feed,
                            :request_id)

      ##
      # Validated run knobs of {Test.call}; the one owner of their defaults and bounds.
      class Options
        ##
        # @param min_items [Integer] minimum extracted items required to pass, >= 0
        # @param strict_quality [Boolean] when true, fail on ship-quality audit thresholds
        # @param compare_enhance [Boolean] diagnostic enhance off vs on comparison on cached HTML
        # @param sample_limit [Integer] maximum number of {Result#items}, >= 0
        # @param probe_native_feed [Boolean] when false, skip the native-feed discovery probe (its extra requests);
        #   the quality report then carries no +native_feed+ and no +:native_feed_present+ warning
        # @param request_id [String, nil] the caller's correlation ID, checked by {RequestService::Context}
        # @return [Options]
        # @raise [InvalidOption] when +min_items+ or +sample_limit+ is not an Integer >= 0, or +probe_native_feed+
        #   is not a Boolean
        def self.build(min_items: 1, strict_quality: false, compare_enhance: false, sample_limit: 3, # rubocop:disable Metrics/ParameterLists
                       probe_native_feed: true, request_id: nil)
          raise InvalidOption, "probe_native_feed must be true or false, got #{probe_native_feed.inspect}" unless
            [true, false].include?(probe_native_feed)

          new(min_items: Option.integer(:min_items, min_items, min: 0), strict_quality:, compare_enhance:,
              sample_limit: Option.integer(:sample_limit, sample_limit, min: 0), probe_native_feed:, request_id:)
        end
      end

      ##
      # Tests a configuration by validating schema and executing live feed extraction. Also takes the
      # {Options.build} keywords +min_items+ (1), +strict_quality+ (false), +compare_enhance+ (false) and
      # +sample_limit+ (3), +probe_native_feed+ (true), +request_id+ (nil).
      #
      # @param config_input [Hash, String] config hash, YAML string, or file path
      # @param feed_name [String, nil] optional feed name for multi-feed files
      # @param params [Hash] optional dynamic feed parameters
      # @param strategy [Symbol, nil] optional strategy override
      # @return [Html2rss::Curation::Test::Result]
      def self.call(config_input, feed_name = nil, params: {}, strategy: nil, **)
        run(config_input, feed_name, params, strategy, Options.build(**))
      end

      def self.run(config_input, feed_name, params, strategy, settings)
        raw_config, validation = Config.resolve_and_validate(config_input, feed_name:, params:)
        return validation_failure_result(validation, raw_config) unless validation.success?

        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        config = build_test_config(raw_config, strategy, params)
        execute_timed_pipeline(raw_config, config, started, settings)
      rescue Html2rss::Error => error
        duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        execution_failure_result(error, raw_config, duration)
      end
      private_class_method :run

      def self.build_test_config(raw_config, strategy, params)
        raw_config[:strategy] = strategy.to_sym if strategy
        raw_config[:params] = params if params&.any?
        Config.from_hash(raw_config)
      end
      private_class_method :build_test_config

      def self.execute_timed_pipeline(raw_config, config, started, settings)
        feed_result, pipeline_outcome = extract_feed(raw_config, settings.request_id)
        duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        rss_doc = feed_result.to_rss
        quality_report = Quality.report_for(rss_doc.items, channel_url: raw_config.dig(:channel, :url).to_s, config:,
                                                           feed_result:, pipeline_outcome:,
                                                           probe_native_feed: settings.probe_native_feed,
                                                           request_id: settings.request_id)
        enhance_compare = build_enhance_compare(config, pipeline_outcome) if settings.compare_enhance

        measured = Measured.new(feed_result:, rss_doc:, duration:, quality_report:, enhance_compare:)
        build_test_result(raw_config, measured, settings, pipeline_outcome)
      end
      private_class_method :execute_timed_pipeline

      # The articles the feed renders, so samples and items agree with the feed's own item count.
      def self.renderable_articles(pipeline_outcome)
        pipeline_outcome.articles.select { |article| FeedBuilder::ItemPresentation.renderable?(article) }
      end
      private_class_method :renderable_articles

      def self.build_test_result(raw_config, measured, settings, pipeline_outcome) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength -- one Result literal
        measured => { feed_result:, rss_doc:, duration:, quality_report:, enhance_compare: }
        outcome = Policy.evaluate(item_count: rss_doc.items.size, min_items: settings.min_items,
                                  strict_quality: settings.strict_quality, quality_report:)
        articles = renderable_articles(pipeline_outcome)

        Result.new(
          success: outcome.passed,
          item_count: rss_doc.items.size,
          sample_items: extract_samples(articles),
          items: ItemSample.call(articles, limit: settings.sample_limit),
          channel_title: feed_result.channel_title,
          channel_url: raw_config.dig(:channel, :url).to_s,
          strategy_used: feed_result.status.selected_strategy || raw_config[:strategy] ||
                         RequestService.default_strategy_name,
          duration_seconds: duration.round(3),
          validation_issues: nil,
          error_message: outcome.error_message,
          failure_kind: outcome.failure_kind,
          rss: outcome.passed ? rss_doc.to_s : nil,
          quality_report:,
          enhance_compare:,
          response_body: pipeline_outcome.response.body,
          dom_outline: DomOutline.for_response(pipeline_outcome.response, empty: rss_doc.items.empty?),
          feed_result: (feed_result if outcome.passed)
        )
      end
      private_class_method :build_test_result

      def self.extract_samples(articles, limit: 3)
        articles.first(limit).map do |article|
          { title: article.title.to_s.strip, url: article.url.to_s, published_at: article.published_at }
        end
      end
      private_class_method :extract_samples

      def self.extract_feed(raw_config, request_id)
        outcome, feed_result = FeedPipeline.new(raw_config, request_id:).to_outcome_and_result
        [feed_result, outcome]
      end
      private_class_method :extract_feed

      def self.build_enhance_compare(config, pipeline_outcome)
        return nil unless config.selectors

        EnhanceAudit.compare(
          response: pipeline_outcome.response,
          selectors: config.selectors,
          time_zone: config.time_zone,
          vocabulary: Quality.vocabulary_for(config, pipeline_outcome)
        )
      end
      private_class_method :build_enhance_compare

      def self.validation_failure_result(report, raw_config) # rubocop:disable Metrics/MethodLength
        Result.new(
          success: false,
          item_count: 0,
          sample_items: [],
          channel_title: raw_config.dig(:channel, :title),
          channel_url: raw_config.dig(:channel, :url),
          strategy_used: raw_config[:strategy],
          duration_seconds: 0.0,
          validation_issues: report.issues,
          error_message: 'Configuration schema validation failed',
          failure_kind: FailureKind[:schema],
          rss: nil,
          quality_report: nil
        )
      end
      private_class_method :validation_failure_result

      def self.execution_failure_result(error, raw_config, duration) # rubocop:disable Metrics/MethodLength
        Result.new(
          success: false,
          item_count: 0,
          sample_items: [],
          channel_title: raw_config.dig(:channel, :title),
          channel_url: raw_config.dig(:channel, :url),
          strategy_used: raw_config[:strategy],
          duration_seconds: duration.round(3),
          validation_issues: nil,
          error_message: "#{error.class}: #{error.message}",
          failure_kind: FailureKind[:execution],
          rss: nil,
          quality_report: nil,
          dom_outline: error.diagnostics.fetch(:dom_outline, []),
          error:
        )
      end
      private_class_method :execution_failure_result
    end
  end
end
