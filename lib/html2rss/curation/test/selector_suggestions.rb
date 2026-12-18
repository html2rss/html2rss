# frozen_string_literal: true

module Html2rss
  module Curation
    module Test
      ##
      # Selector fixes for the warnings that point at one selector: +dropped_without_url+ and +duplicate_urls+ (url),
      # +short_titles+, +low_word_count+ (a title below {AutoSource::Cleanup::MIN_WORDS}) and +run_together_titles+
      # (title). A candidate becomes a suggestion only when
      # re-extracting the response already fetched with the patch applied clears the warning's own metric, judged by
      # the audit's rules ({Quality.title_metrics}), so a warning without a working candidate gets no suggestion.
      # Patches use only +selectors+, a key clients already sign. Sibling of {EnhanceAudit.suggestions}.
      module SelectorSuggestions
        # Url candidate: the first anchor inside each matched item.
        URL_PATCH = { selectors: { url: { selector: 'a[href]', extractor: 'href' }.freeze }.freeze }.freeze
        private_constant :URL_PATCH

        # Headline probe: the link inside each item's heading, to confirm the first link is the headline's.
        HEADLINE_URL_PATCH = {
          selectors: { url: { selector: %w[h1 h2 h3 h4 h5 h6].map { |tag| "#{tag} a[href]" }.join(', '),
                              extractor: 'href' }.freeze }.freeze
        }.freeze
        private_constant :HEADLINE_URL_PATCH

        # Warning code => what the url candidate fixes. One extraction serves both.
        URL_SUMMARIES = {
          dropped_without_url: 'Read each item URL from its first link: the current url selector misses items that ' \
                               'carry one.',
          duplicate_urls: 'Read each item URL from its first link: the current url selector reads one URL for ' \
                          'every item.'
        }.freeze
        private_constant :URL_SUMMARIES

        # Title candidates, best first: headings only. A link or a class pattern such as +title+ also matches
        # category links and subtitles, which no guard here can tell from a headline.
        TITLE_SELECTORS = %w[h1 h2 h3 h4 h5 h6].freeze
        private_constant :TITLE_SELECTORS

        # Warning code => the title metric its fix must bring to zero.
        TITLE_METRICS = {
          short_titles: :short_title_count, low_word_count: :low_word_count,
          run_together_titles: :run_together_title_count
        }.freeze
        private_constant :TITLE_METRICS

        # One extraction of the page: the articles the selectors yield and their drop tallies.
        Run = Data.define(:articles, :drops)
        private_constant :Run

        Probe = Data.define(:response, :selectors, :time_zone, :vocabulary)
        private_constant :Probe

        ##
        # The page and settings every candidate is extracted with, the patch deep-merged into the selectors as a
        # client applies it.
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
          codes = warnings & [*URL_SUMMARIES.keys, *TITLE_METRICS.keys]
          return {} if codes.empty? || selectors.nil?

          probe = Probe.new(response:, selectors:, time_zone:, vocabulary:)
          baseline = probe.run
          url_fixes(codes & URL_SUMMARIES.keys, probe, baseline).merge(title_fixes(codes & TITLE_METRICS.keys, probe,
                                                                                   baseline))
        end

        # The url patch is extracted once for every url warning that fired, then judged for each.
        def self.url_fixes(codes, probe, baseline)
          return {} if codes.empty?

          run = probe.run(URL_PATCH)
          return {} unless unique_urls(run) > unique_urls(baseline)

          codes.select { |code| url_clears?(code, run, baseline, probe) }
               .to_h { |code| [code, [{ patch: URL_PATCH, summary: URL_SUMMARIES.fetch(code) }]] }
        end
        private_class_method :url_fixes

        # +dropped_without_url+: every item the config already read keeps its URL and the missing ones are all read.
        # +duplicate_urls+: the one URL read for every item is what the patch replaces, so the baseline gives no
        # evidence; instead the first link and the link inside the item's heading must agree on every item, so a
        # category, author or hub link ahead of the headline never passes.
        def self.url_clears?(code, run, baseline, probe)
          if code == :duplicate_urls
            unique_urls(run) >= 2 && urls(probe.run(HEADLINE_URL_PATCH)) == urls(run)
          else
            !run.drops.key?(Selectors::MISSING_URL_REASON) && (pairs(baseline) - pairs(run)).empty?
          end
        end
        private_class_method :url_clears?

        # Each heading candidate is extracted once and judged for every warning still open whose baseline metric is
        # positive; the first candidate that clears a warning is its fix.
        def self.title_fixes(codes, probe, baseline)
          before = Quality.title_metrics(titles(baseline).reject(&:empty?), probe.vocabulary)
          open = codes.select { |code| before.fetch(TITLE_METRICS.fetch(code)).positive? }
          TITLE_SELECTORS.each_with_object({}) do |selector, fixes|
            break fixes if open.empty?

            cleared = cleared_by(selector, open, before, probe, baseline)
            open -= cleared.keys
            fixes.merge!(cleared)
          end
        end
        private_class_method :title_fixes

        # @return [Hash{Symbol => Array<Hash>}] the open warnings the +selector+ candidate clears
        def self.cleared_by(selector, open, before, probe, baseline)
          patch = { selectors: { title: { selector: } } }
          run = probe.run(patch)
          return {} unless same_items?(run, baseline)

          after = Quality.title_metrics(titles(run), probe.vocabulary)
          open.select { |code| clears?(after, before, TITLE_METRICS.fetch(code)) }.to_h do |code|
            [code, [{ patch:, summary: "Read titles from #{selector}: the current ones trigger #{code}." }]]
          end
        end
        private_class_method :cleared_by

        # The candidate leaves the items and their URLs as they are and repeats no title more. An item left without a
        # title counts as short and low-word in {Quality.title_metrics}, so no separate empty check is needed.
        def self.same_items?(run, baseline)
          run.articles.map(&:url) == baseline.articles.map(&:url) &&
            repeats(titles(run)) <= repeats(titles(baseline))
        end
        private_class_method :same_items?

        def self.repeats(titles) = titles.size - titles.uniq.size
        private_class_method :repeats

        def self.clears?(after, before, metric)
          after.fetch(metric).zero? && after.fetch(:junk_title_count) <= before.fetch(:junk_title_count)
        end
        private_class_method :clears?

        # Title and URL of each item: a url patch leaves titles alone, so an item the config already read keeps its
        # identity as this pair.
        def self.pairs(run) = run.articles.map { |article| [article.title, article.url] }
        private_class_method :pairs

        def self.titles(run) = run.articles.map { |article| article.title.to_s }
        private_class_method :titles

        def self.urls(run) = run.articles.map(&:url)
        private_class_method :urls

        def self.unique_urls(run) = urls(run).uniq.size
        private_class_method :unique_urls
      end
    end
  end
end
