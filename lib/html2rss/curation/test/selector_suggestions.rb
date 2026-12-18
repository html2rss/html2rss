# frozen_string_literal: true

module Html2rss
  module Curation
    module Test
      ##
      # Selector fixes for the warnings that point at one selector: +dropped_without_url+, +short_titles+ and
      # +low_word_count+ (a title below {AutoSource::Cleanup::MIN_WORDS}). A candidate becomes a suggestion only when
      # re-extracting the response already fetched with the patch applied clears the warning's own metric, judged by
      # the audit's rules ({Quality.title_metrics}), so a warning without a working candidate gets no suggestion.
      # Patches use only +selectors+, a key clients already sign. Sibling of {EnhanceAudit.suggestions}.
      module SelectorSuggestions
        # Url candidate: the first anchor inside each matched item.
        URL_PATCH = { selectors: { url: { selector: 'a[href]', extractor: 'href' }.freeze }.freeze }.freeze
        private_constant :URL_PATCH

        URL_SUMMARY = 'Read each item URL from its first link: the current url selector misses items that carry one.'
        private_constant :URL_SUMMARY

        # Title candidates, best first: a heading, a title-classed node, then the item's first link.
        TITLE_SELECTORS = %w[h1 h2 h3 h4 h5 h6 [class*=title] a].freeze
        private_constant :TITLE_SELECTORS

        # Warning code => the title metric its fix must bring to zero.
        TITLE_METRICS = { short_titles: :short_title_count, low_word_count: :low_word_count }.freeze
        private_constant :TITLE_METRICS

        # One extraction of the page: the articles the selectors yield and their drop tallies.
        Run = Data.define(:articles, :drops)
        private_constant :Run

        Probe = Data.define(:response, :selectors, :time_zone, :vocabulary)
        private_constant :Probe

        ##
        # The page and settings every candidate is extracted with: extraction with +patch+ deep-merged into the selectors, as a client applies it.
        class Probe
          # @param patch [Hash{Symbol => Object}] a config fragment; only its +selectors+ matter
          # @return [Run]
          def run(patch = {})
            merged = HashUtil.deep_merge(selectors, patch.fetch(:selectors, {}))
            engine = Selectors.new(response, selectors: merged, time_zone:, vocabulary:)
            articles = engine.articles
            Run.new(articles:, drops: engine.admission_drops)
          end
        end

        ##
        # @param warnings [Array<Symbol>] the report's warning codes
        # @param selectors [Hash{Symbol => Object}, nil] +nil+ for an auto-source-only config, which has none to patch
        # @param response [Html2rss::RequestService::Response] the page the feed was built from
        # @param time_zone [String]
        # @param vocabulary [Vocabulary::Scope]
        # @return [Hash{Symbol => Array<Hash>}] warning code => candidate fixes, each +{ patch:, summary: }+
        def self.call(warnings:, selectors:, response:, time_zone:, vocabulary:)
          codes = warnings & [:dropped_without_url, *TITLE_METRICS.keys]
          return {} if codes.empty? || selectors.nil?

          probe = Probe.new(response:, selectors:, time_zone:, vocabulary:)
          baseline = probe.run
          codes.filter_map do |code|
            fix = fix_for(code, probe, baseline)
            [code, [fix]] if fix
          end.to_h
        end

        def self.fix_for(code, probe, baseline)
          code == :dropped_without_url ? url_fix(probe, baseline) : title_fix(code, probe, baseline)
        end
        private_class_method :fix_for

        def self.url_fix(probe, baseline)
          run = probe.run(URL_PATCH)
          return if run.drops.key?(Selectors::MISSING_URL_REASON) || unique_urls(run) <= unique_urls(baseline)

          { patch: URL_PATCH, summary: URL_SUMMARY }
        end
        private_class_method :url_fix

        def self.title_fix(code, probe, baseline)
          metric = TITLE_METRICS.fetch(code)
          before = Quality.title_metrics(titles(baseline).reject(&:empty?), probe.vocabulary)
          return unless before.fetch(metric).positive?

          TITLE_SELECTORS.each do |selector|
            patch = { selectors: { title: { selector: } } }
            run = probe.run(patch)
            return { patch:, summary: "Read item titles from #{selector}: the current ones trigger #{code}." } if
              clears?(run, metric, before, probe.vocabulary)
          end
          nil
        end
        private_class_method :title_fix

        def self.clears?(run, metric, before, vocabulary)
          after = Quality.title_metrics(titles(run), vocabulary)
          after.fetch(metric).zero? && after.fetch(:junk_title_count) <= before.fetch(:junk_title_count)
        end
        private_class_method :clears?

        def self.titles(run) = run.articles.map { |article| article.title.to_s }
        private_class_method :titles

        def self.unique_urls(run) = run.articles.map(&:url).uniq.size
        private_class_method :unique_urls
      end
    end
  end
end
