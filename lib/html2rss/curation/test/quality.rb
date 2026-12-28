# frozen_string_literal: true

module Html2rss
  module Curation
    module Test
      ##
      # Sole owner of what makes a tested feed bad: the audit metrics, the warn-only warnings, the strict-quality
      # thresholds and the failure reasons. {Test.call} and the MCP apply gate read a {QualityReport} built here;
      # {Policy} maps its {QualityReport#failure_reasons} onto pass/fail. Title junk rules stay with the admission
      # owner ({AutoSource::Cleanup.junk_reason}); {EnhanceAudit} owns the enhance metrics merged in below.
      module Quality # rubocop:disable Metrics/ModuleLength -- the sole owner of the audit, its thresholds and its fixes' reads
        # Minimum present-title length before short-title warnings.
        MIN_TITLE_LENGTH = 4

        # Fewer items than this make an automatic feed poor (+:sparse+).
        POOR_MIN_ITEMS = 5

        # A median title shorter than this reads as a label list, not headlines. It counts characters, not words
        # or display width, so CJK headlines (dense in characters: the corpus median is 25 for a good CJK site)
        # sit well above it; a CJK feed of 14-character headlines would be rated poor when undated.
        POOR_MEDIAN_TITLE_LENGTH = 15

        ##
        # Owner of the navigation-menu signs {Quality} warns about: titles of run-together words and descriptions
        # that are mostly a bullet list.
        module Navigation
          # Lowercase-to-uppercase joins ("VisitOpening HoursReaching") that make a title read as flattened markup;
          # several are required so brand names like "iPhone" or "McDonald's" never count.
          MIN_TITLE_JOINS = 3

          # Bullet lines that make a description a list.
          MIN_LIST_LINES = 3

          # A navigation menu repeats, so a sign warns only when at least this many items show it.
          MIN_ITEMS = 2

          # A line that opens with a list marker (+<li>+ markers are added by {.list_description?}).
          BULLET_LINE = /\A[-*•·▪‣]\s/

          ##
          # @param title [String]
          # @return [Boolean]
          def self.run_together_title?(title) = title.scan(/\p{Ll}\p{Lu}/).size >= MIN_TITLE_JOINS

          ##
          # @param html [String, nil] an item description
          # @return [Boolean] whether over half its lines (at least {MIN_LIST_LINES}) are list lines
          def self.list_description?(html)
            lines = text_lines(html)
            bullets = lines.count { |line| line.match?(BULLET_LINE) }
            bullets >= MIN_LIST_LINES && bullets * 2 > lines.size
          end

          # Non-empty text lines of the description, with each +<li>+ made a marked line of its own.
          def self.text_lines(html)
            fragment = Nokogiri::HTML5.fragment(html)
            fragment.css('li').each { |li| li.content = "• #{li.text}\n" }
            fragment.text.lines.map(&:strip).reject(&:empty?)
          end
          private_class_method :text_lines

          ##
          # @param items [Array<RSS::Rss::Channel::Item>]
          # @return [Integer] how many items carry a list description
          def self.list_description_count(items) = items.count { |item| list_description?(item.description) }

          ##
          # @param metrics [Hash{Symbol => Integer}] audit metrics
          # @param key [Symbol] the metric counting items that show the sign
          # @return [Boolean] whether half or more of the items (at least {MIN_ITEMS}) show it
          def self.share?(metrics, key)
            count = metrics.fetch(key)
            count >= MIN_ITEMS && count * 2 >= metrics.fetch(:item_count)
          end
        end

        # Audit of a feed's items: warnings and metrics (no mutation of the items).
        Audit = Data.define(:warnings, :metrics)

        ##
        # Builds the ship-quality report for rendered RSS items (shared by test and MCP apply).
        #
        # @param items [Array<RSS::Rss::Channel::Item>] the items of the one rendered document
        # @param channel_url [String]
        # @param config [Html2rss::Config]
        # @param feed_result [Html2rss::FeedResult]
        # @param pipeline_outcome [Html2rss::FeedPipeline::PipelineOutcome]
        # @param probe_native_feed [Boolean] when false, skip syndication discovery (apply ship gate);
        #   when true, discovery reads the page in +pipeline_outcome.response+ (no extra page fetch)
        # @param request_id [String, nil] the caller's correlation ID for the discovery requests
        # @return [QualityReport]
        def self.report_for(items, channel_url:, config:, feed_result:, pipeline_outcome:, # rubocop:disable Metrics/ParameterLists
                            probe_native_feed: true, request_id: nil)
          if probe_native_feed
            native_feed = probe_native_feed_url(channel_url, config, pipeline_outcome.response, request_id)&.to_s
          end
          measured = audit(items, vocabulary: vocabulary_for(config, pipeline_outcome))
          report = QualityReport.from_audit(measured, native_feed:,
                                                      rating_reasons: rating_reasons_for(config, measured.metrics))
          report = report.amend([:url_mismatch], { url_mismatch: true }) if url_mismatch?(channel_url, feed_result)
          report = amend_dropped_items(report, pipeline_outcome)
          report = amend_selector_suggestions(report, config, pipeline_outcome)
          amend_enhance(report, config, pipeline_outcome)
        end

        ##
        # The page scope the feed itself reads, so the audit agrees with it under a +channel.language+ override.
        #
        # @param config [Html2rss::Config]
        # @param pipeline_outcome [Html2rss::FeedPipeline::PipelineOutcome]
        # @return [Vocabulary::Scope]
        def self.vocabulary_for(config, pipeline_outcome)
          Vocabulary[Channel.language_for(pipeline_outcome.response, config.channel)]
        end

        ##
        # @param items [Array<RSS::Rss::Channel::Item>]
        # @param vocabulary [Vocabulary::Scope] the scope of the page the feed was built from, so a page-only
        #   language's read-more titles count as junk like the feed's own cleanup
        # @return [Audit]
        def self.audit(items, vocabulary:)
          all_titles = items.map { |item| Article::Title.collapse(item.title).to_s }
          titled = title_metrics(all_titles.reject(&:empty?), vocabulary)
          metrics = {
            item_count: items.size,
            unique_url_count: unique_url_count(items),
            **titled, **rating_title_metrics(all_titles, titled),
            dated_count: items.count(&:pubDate),
            list_description_count: Navigation.list_description_count(items)
          }.freeze
          Audit.new(warnings: warnings(metrics), metrics:)
        end

        ##
        # Strict-quality failure reasons: the one threshold table.
        #
        # @param metrics [Hash{Symbol => Integer}] audit metrics
        # @return [Array<Symbol>] among +:duplicate_urls+, +:generic_titles+ (over half the items), +:short_titles+
        def self.failure_reasons(metrics)
          reasons = []
          reasons << :duplicate_urls if duplicate_urls?(metrics)
          reasons << :generic_titles if metrics.fetch(:junk_title_count) > (metrics.fetch(:item_count) / 2.0)
          reasons << :short_titles if short_titles?(metrics)
          reasons
        end

        ##
        # The one rating rule: why a feed is poor for a first-time user, from the audit metrics alone.
        #
        # @param metrics [Hash{Symbol => Integer}] audit metrics
        # @return [Array<Symbol>] +:sparse+ (fewer than {POOR_MIN_ITEMS} items) and +:undated_short_titles+ (most
        #   items undated and most titles thin, or the median title shorter than {POOR_MEDIAN_TITLE_LENGTH})
        def self.rating_reasons(metrics)
          count = metrics.fetch(:item_count)
          reasons = []
          reasons << :sparse if count < POOR_MIN_ITEMS
          reasons << :undated_short_titles if count.positive? && metrics.fetch(:dated_count) * 2 < count &&
                                              short_titles_majority?(metrics)
          reasons
        end

        # Only an automatic feed (+auto_source+, no +selectors+) is rated; a hand-written selector config is not.
        def self.rating_reasons_for(config, metrics)
          rating_reasons(metrics) if config.selectors.nil?
        end
        private_class_method :rating_reasons_for

        def self.short_titles_majority?(metrics)
          metrics.fetch(:thin_title_count) * 2 > metrics.fetch(:item_count) ||
            metrics.fetch(:median_title_length) < POOR_MEDIAN_TITLE_LENGTH
        end
        private_class_method :short_titles_majority?

        # Median of all item title lengths; an item without a title counts as 0.
        def self.median(values) = values.sort[values.size / 2] || 0
        private_class_method :median

        def self.warnings(metrics)
          warnings = []
          warnings << :duplicate_urls if duplicate_urls?(metrics)
          warnings << :generic_titles if metrics.fetch(:junk_title_count).positive?
          warnings << :short_titles if short_titles?(metrics)
          warnings << :low_word_count if metrics.fetch(:low_word_count).positive?
          warnings << :run_together_titles if Navigation.share?(metrics, :run_together_title_count)
          warnings << :list_descriptions if Navigation.share?(metrics, :list_description_count)
          warnings.freeze
        end
        private_class_method :warnings

        ##
        # @param titles [Array<String>] present item titles
        # @param vocabulary [Vocabulary::Scope]
        # @return [Hash{Symbol => Integer}] the title counts the audit warns on
        def self.title_metrics(titles, vocabulary)
          reasons = titles.map { |title| AutoSource::Cleanup.title_reject_reason(title, vocabulary:) }
          {
            junk_title_count: reasons.count { |reason| reason && reason != :low_word_count },
            short_title_count: titles.count { |title| title.length < MIN_TITLE_LENGTH },
            low_word_count: reasons.count(:low_word_count),
            run_together_title_count: titles.count { |title| Navigation.run_together_title?(title) },
            thin_title_count: thin_title_count(titles, reasons)
          }
        end

        # Titles Cleanup rejects or under {MIN_TITLE_LENGTH}.
        def self.thin_title_count(titles, reasons)
          titles.zip(reasons).count { |title, reason| reason || title.length < MIN_TITLE_LENGTH }
        end
        private_class_method :thin_title_count

        # The rating's title facts over every item: an item without a title is thin and has length 0.
        def self.rating_title_metrics(all_titles, present_metrics)
          missing = all_titles.count(&:empty?)
          { thin_title_count: present_metrics.fetch(:thin_title_count) + missing,
            median_title_length: median(all_titles.map(&:length)) }
        end
        private_class_method :rating_title_metrics

        def self.duplicate_urls?(metrics) = metrics.fetch(:item_count) >= 2 && metrics.fetch(:unique_url_count) < 2
        private_class_method :duplicate_urls?

        def self.short_titles?(metrics) = metrics.fetch(:short_title_count).positive?
        private_class_method :short_titles?

        # Distinct article URLs among the items, compared by {Url#article_identity}. A page whose every item
        # links a non-empty anchor (+page#v2+, +page#v3+: release notes, warning lists) counts each distinct
        # anchor, since its feed guids and links stay unique; a page with any anchorless item (+/post+ beside
        # +/post#comments+) counts once.
        def self.unique_url_count(items)
          urls = items.filter_map { |item| Url.sanitize(item.link) }
          urls.group_by(&:article_identity).sum do |_identity, page_urls|
            anchors = page_urls.map { |url| url.fragment.to_s }
            anchors.include?('') ? 1 : anchors.uniq.size
          end
        end
        private_class_method :unique_url_count

        # Items the audit never sees. Selector matches dropped for having no URL ({Selectors#admission_drops}) show
        # as +dropped_without_url+: a count of matched nodes, not of rendered items (those always have a URL), so a
        # count above +item_count+ means the items selector is too broad or the +url+ selector misses. Items dropped
        # on purpose (+items.exclude+, +filters.exclude+) show as +excluded_items+, so an exclusion that eats the
        # feed is visible.
        def self.amend_dropped_items(report, pipeline_outcome)
          drops = pipeline_outcome.admission_drops
          missing = drops.fetch(Selectors::MISSING_URL_REASON, 0)
          excluded = drops.values_at(Selectors::EXCLUDED_REASON, Config::Filters::EXCLUDED_REASON).compact.sum
          report = report.amend([:dropped_without_url], { dropped_without_url: missing }) unless missing.zero?
          excluded.zero? ? report : report.amend([], { excluded_items: excluded })
        end
        private_class_method :amend_dropped_items

        def self.amend_selector_suggestions(report, config, pipeline_outcome)
          fixes = SelectorSuggestions.call(warnings: report.warnings, selectors: config.selectors,
                                           response: pipeline_outcome.response, time_zone: config.time_zone,
                                           vocabulary: vocabulary_for(config, pipeline_outcome))
          report.amend([], {}, added_suggestions: fixes)
        end
        private_class_method :amend_selector_suggestions

        def self.amend_enhance(report, config, pipeline_outcome)
          return report unless config.selectors&.dig(:items, :enhance)

          slice = EnhanceAudit.probe(response: pipeline_outcome.response, selectors: config.selectors,
                                     time_zone: config.time_zone, vocabulary: vocabulary_for(config, pipeline_outcome))
          return report unless slice

          report.amend(slice.warnings, { enhance_gains: slice.enhance_gains.to_h })
        end
        private_class_method :amend_enhance

        def self.url_mismatch?(channel_url, feed_result)
          status = feed_result.status
          final = status.scrape_url.to_s
          final = status.entry_url.to_s if final.empty?
          !Url.from_absolute(channel_url).same_document?(Url.from_absolute(final))
        rescue Html2rss::InvalidUrl
          false
        end
        private_class_method :url_mismatch?

        # The page the pipeline fetched (where any redirect landed) is the page probed, as in Recon and Capture: no
        # extra page fetch.
        def self.probe_native_feed_url(channel_url, config, response, request_id)
          return nil if channel_url.empty?

          resources = FeedPipeline::RuntimePolicy.resources_for(config)
          strategy = FeedPipeline::StrategyPlan.concrete_for_diagnostic(config.strategy)
          session = RequestSession.build(config:, strategy:, budget: resources.budget, policy: resources.policy,
                                         request_id:)
          Syndication::Discovery.native_feed_url(response:, request_session: session)
        rescue Html2rss::Error
          nil
        end
        private_class_method :probe_native_feed_url
      end
    end
  end
end
