# frozen_string_literal: true

module Html2rss
  class AutoSource
    ##
    # Cleanup is responsible for cleaning up the extracted articles.
    # It applies various strategies to filter and refine the article list.
    # Producer of the auto-source admission drop tallies for {Html2rss::Status}; {Html2rss::Selectors} tallies
    # its own +missing_url+ drops.
    class Cleanup # rubocop:disable Metrics/ClassLength -- reject steps + tallies stay co-located
      # Default cleanup behavior for auto-sourced article lists.
      DEFAULT_CONFIG = {
        keep_different_domain: false,
        keep_sponsored: false
      }.freeze

      # Minimum word count ({WordCount}) for present titles.
      MIN_WORDS = 3
      # Seconds a dated page card and a native feed item of one title may lie apart and still be one story.
      FOLD_WINDOW = 86_400

      # Allowed URL schemes for article filtering.
      VALID_SCHEMES = Set['http', 'https'].freeze

      # Photo-credit agencies (single list → junk title regexes).
      CREDIT_AGENCIES = [
        'AFP',
        'Getty(?:\s+Images)?',
        'Reuters',
        'dpa',
        'Imagn'
      ].freeze
      private_constant :CREDIT_AGENCIES

      AGENCY_ALT = CREDIT_AGENCIES.join('|').freeze
      private_constant :AGENCY_ALT

      # Sole denylist for extracted titles. Order: higher-frequency reasons first.
      JUNK_TITLE_RULES = [
        [:credit, %r{\A(?:#{AGENCY_ALT})(?:\s*/\s*(?:#{AGENCY_ALT}))*\z}ix],
        [:credit, /\A(?:Image|Photo|Credit)\s*[:|]?\s*(?:#{AGENCY_ALT})\b/ix],
        [:credit, /\ACourtesy\b.+\b(?:via|pool|Handout|#{AGENCY_ALT})\b/ix],
        [:credit, /\bHandout\b.+\b(?:#{AGENCY_ALT})\b|\b(?:#{AGENCY_ALT})\b.+\bHandout\b/ix],
        [:credit, /\A(?:Live\s+Updates|Analysis)\s*[•·.:-]?\s*.*\b(?:#{AGENCY_ALT})\b/ix],
        [:cms_token, /\A(?:lucy\.\w[\w.-]*|methode[-.][\w.-]+)\z/i],
        [:json_blob, /\A\{\s*["']?text["']?\s*:/],
        [:slug, /\A\p{Alnum}+(?:[-_]\p{Alnum}+){2,}\z/],
        [:date_prefix, /\A\d{4}(?:[\s.-]+\d{1,2}){2}\b/],
        [:titleized_path, /\A(?:\d+|\p{Lu}[\p{L}\p{M}]*)(?:\s+(?:\d+|\p{Lu}[\p{L}\p{M}]*))*\s+\d{6,}\z/],
        [:video_chrome, /\AClipped\s+From\s+Video\b/i],
        [:video_chrome, /\AVideo\s*[•·]/i],
        [:template, /\ACreated\s+from\s+Template\s+ID\b/i],
        [:template, /(\{\{[^}]+\}\}|%\{\w+\})/],
        [:cta, /\Apdf\z/i]
      ].freeze
      private_constant :JUNK_TITLE_RULES

      # Owner of the read-more vocabulary ("Read more", "More about X" in every {Vocabulary::LANGUAGES}
      # language): a +:cta+ title.

      # Admitted articles plus reason → count tallies for drops.
      Result = Data.define(:articles, :drop_tallies)

      # Config key / CLI flag named when different_domain drops emptied admission.
      # Opt-in trusts the remote source for off-domain link targets (no affiliation check).
      DIFFERENT_DOMAIN_HINT =
        'auto_source.cleanup.keep_different_domain: true (or --keep-different-domain); ' \
        'allows published items to link to any domain supplied by the source'

      # Config key / CLI flag named when sponsored drops emptied admission.
      SPONSORED_HINT =
        'auto_source.cleanup.keep_sponsored: true (or --keep-sponsored); ' \
        'keeps items the page marks as sponsored'

      ADMISSION_HINTS = { 'different_domain' => DIFFERENT_DOMAIN_HINT, 'sponsored' => SPONSORED_HINT }.freeze
      private_constant :ADMISSION_HINTS

      class << self
        # Mitigating config hints when admission drops emptied a non-empty capture.
        # Other drop reasons remain counts only.
        #
        # @param drop_tallies [Hash{String => Integer}]
        # @return [String, nil]
        def admission_hint(drop_tallies)
          hints = ADMISSION_HINTS.select { |reason, _| drop_tallies.fetch(reason, 0).positive? }.values
          hints.join(' | ') unless hints.empty?
        end

        # @param articles [Array<Article>] extracted article candidates
        # @param url [Html2rss::Url] feed source URL used for same-host filtering
        # @param vocabulary [Vocabulary::Scope] the page language's scope, for the destination rules
        # @param keep_different_domain [Boolean] when true, keep items whose URLs are on a
        #   different domain than +url+ (source-controlled off-domain links; default false)
        # @param feed_url [Html2rss::Url, nil] the native feed the page advertises and that was read
        #   ({Scraper::NativeFeed#feed_url}); that feed's own items may also link to its domain, or be their
        #   own audio/video file on any domain
        # @param keep_sponsored [Boolean] when true, keep items the page marks as sponsored
        #   (default false)
        # @param corroboration [Corroboration, nil] page check for structured-tier items, run
        #   before dedupe so a dropped structured copy leaves the URL to a later tier
        # @param classifier [LinkDestination::TextClassifier] the page's label reader, shared across the run
        # @param facts [#call] URL to route facts; the page's memo ({Scoring::LinkResolver#facts_for}) in a run
        # @param page_links [#call, nil] lazy source of the page's {PageLinks}: the one article identity
        #   ({PageLinks#identity}), the placement params dropped from item URLs, and the sponsorship check
        # @return [Result] cleaned articles and frozen drop tallies
        # rubocop:disable-next Metrics/ParameterLists -- the admission inputs stay explicit
        def call(articles, url:, vocabulary:, keep_different_domain: DEFAULT_CONFIG.fetch(:keep_different_domain),
                 keep_sponsored: DEFAULT_CONFIG.fetch(:keep_sponsored), corroboration: nil, page_links: nil,
                 feed_url: nil, classifier: LinkDestination::TextClassifier.for(vocabulary),
                 facts: ->(url) { LinkDestination::DestinationFacts.build(url, vocabulary:) })
          new(articles, identity: page_identity(page_links), vocabulary:, classifier:, facts:)
            .admit(url:, feed_url:, corroboration:, page_links:, keep_different_domain:, keep_sponsored:)
        end

        # First matching junk reason for a title, or nil when the title is acceptable.
        #
        # @param title [String, nil] candidate title text
        # @param vocabulary [Vocabulary::Scope] the page language's scope, for the read-more labels
        # @param classifier [LinkDestination::TextClassifier] the page's label reader
        # @return [Symbol, nil]
        def junk_reason(title, vocabulary:, classifier: LinkDestination::TextClassifier.for(vocabulary))
          return if title.nil?

          normalized = normalize_title(title)
          return if normalized.empty?

          JUNK_TITLE_RULES.find { |_, pattern| pattern.match?(normalized) }&.first ||
            (:cta if classifier.read_more?(normalized))
        end

        # The one admission verdict on a title: a junk reason, else +:low_word_count+ below {MIN_WORDS}. The page
        # scrapers' admission ({#reject_low_quality_titles!}), the feed audit and capture's selector comparison all
        # read it.
        #
        # @param title [String, nil] candidate title text
        # @param vocabulary [Vocabulary::Scope] the page language's scope, for the read-more labels
        # @param classifier [LinkDestination::TextClassifier] the page's label reader
        # @return [Symbol, nil] +nil+ when the title is acceptable
        def title_reject_reason(title, vocabulary:, classifier: LinkDestination::TextClassifier.for(vocabulary))
          junk_reason(title, vocabulary:, classifier:) ||
            (:low_word_count unless WordCount.at_least?(title, MIN_WORDS))
        end

        private

        # The page's one article key ({PageLinks#identity}, which ignores the page's placement params);
        # the plain {Url#article_identity} without a page.
        def page_identity(page_links)
          ->(url) { page_links ? page_links.call.identity(url) : url.article_identity }
        end

        def normalize_title(title)
          StringUtil.squish(title)
        end
      end

      private_class_method :new

      # @param articles [Array<Article>] the candidates, filtered in place
      # @param identity [#call] the page's one article key for a URL
      # @param vocabulary [Vocabulary::Scope] the page language's scope
      # @param classifier [LinkDestination::TextClassifier] the page's label reader
      # @param facts [#call] URL to route facts
      def initialize(articles, identity:, vocabulary:, classifier:, facts:)
        @articles = articles
        @identity = identity
        @vocabulary = vocabulary
        @classifier = classifier
        @facts = facts
        @tallies = Hash.new(0)
      end

      # Runs the ordered reject pipeline once; see {.call} for each input.
      #
      # @param url [Html2rss::Url]
      # @param feed_url [Html2rss::Url, nil]
      # @param corroboration [Corroboration, nil]
      # @param page_links [#call, nil]
      # @param keep_different_domain [Boolean]
      # @param keep_sponsored [Boolean]
      # @return [Result] cleaned articles and frozen drop tallies
      # rubocop:disable-next Metrics/AbcSize, Metrics/MethodLength, Metrics/ParameterLists -- ordered reject pipeline
      def admit(url:, feed_url:, corroboration:, page_links:, keep_different_domain:, keep_sponsored:)
        Log.debug "Cleanup: start with #{articles.size} articles"

        reject_invalid!
        if corroboration
          reject_uncorroborated!(corroboration)
          canonicalize_urls!(corroboration)
        end
        drop_placement_params!(page_links)
        deduplicate_by_url!
        reject_sponsored!(page_links) unless keep_sponsored
        keep_only_http_urls!
        reject_self_links!(url)
        reject_different_domain!(url, feed_url) unless keep_different_domain
        fold_feed_titles!(page_links)
        reject_excluded_destinations!
        reject_low_quality_titles!
        reject_stray_routes!

        Log.debug "Cleanup: end with #{articles.size} articles"
        Result.new(articles:, drop_tallies: tallies.freeze)
      end

      private

      attr_reader :articles, :identity, :tallies, :vocabulary, :classifier, :facts

      def junk_reason(title) = self.class.junk_reason(title, vocabulary:, classifier:)

      def reject_invalid!
        tally_reject!('invalid') { |article| !article.valid? }
      end

      # Tallies each non-keep verdict (+chrome_only+, +not_on_page+, +unlikely+) as its reason;
      # the truthy tally count rejects the item.
      def reject_uncorroborated!(corroboration)
        cohorts = articles.group_by(&:scraper)
        articles.reject! do |article|
          verdict = corroboration.verdict(article, cohort: cohorts.fetch(article.scraper))
          next if verdict == :keep

          tallies[verdict.to_s] += 1
        end
      end

      # Kept structured items take the rendered anchor's URL, so dedupe merges them with the
      # heuristic copy and the feed links the page's canonical form.
      def canonicalize_urls!(corroboration)
        articles.map! do |article|
          canonical = corroboration.canonical_url(article)
          canonical ? article.with_url(canonical) : article
        end
      end

      # Items carry the page's form of their URL, without the placement params that put one story in
      # several slots, so the item guid stays one stable form.
      def drop_placement_params!(page_links)
        return unless page_links

        articles.map! do |article|
          url = page_links.call.without_placement(article.url)
          url.equal?(article.url) ? article : article.with_url(url)
        end
      end

      # One item per article identity: the first copy wins and later copies fill only the fields it
      # lacks ({Article#merge}), so a native feed item keeps its date, guid and title and takes the
      # page card's image. A read-more titled copy always loses to a copy with a real title: the
      # link text is chrome, the other copy carries the headline. A lone read-more copy still fills
      # what the headline copy lacks, such as the card's summary; several are ambiguous and fold away.
      def deduplicate_by_url!
        kept = merged_copies
        folded = articles.size - kept.size
        tallies['duplicate_url'] += folded if folded.positive?
        articles.replace(kept)
      end

      # A native feed item and a page card of the same host that carry exactly the same title are one story under two
      # URLs (the feed's slug URL, the page's short id URL): the feed item stays and takes only the fields it lacks.
      # The title is no identity on its own, so the fold needs a second signal: a title of at least {MIN_WORDS}
      # words (a one-word "Weather" or "Live updates" names many stories), and a card that is undated or published
      # within {FOLD_WINDOW} of the feed item. Only heuristic page cards fold, and only into a feed item: the feed
      # is the one tier whose item is the page's own listing of the same story, so a title match there is a
      # duplicate, while two page cards or a structured item sharing a title may be two stories. A card the page
      # marks as sponsored never folds. Runs after the admission rejects, so a dropped card leaves nothing to fold.
      def fold_feed_titles!(page_links)
        feed = feed_by_title
        cards = articles.select { foldable_card?(_1, feed, page_links) }
        return if cards.empty?

        tallies['duplicate_title'] += cards.size
        articles.replace(fold_cards(feed, cards))
      end

      def foldable_card?(card, feed, page_links)
        item = feed[title_key(card)]
        return false unless item && Scraper::HEURISTIC_SCRAPERS.include?(card.scraper)

        WordCount.at_least?(card.title, MIN_WORDS) && same_time?(card, item) &&
          !page_links&.call&.sponsored?(card.url)
      end

      def same_time?(card, item)
        return true unless card.published_at
        return false unless item.published_at

        (card.published_at.to_time - item.published_at.to_time).abs <= FOLD_WINDOW
      end

      # @return [Hash{Array => Article}] the first native feed item of each host and title
      def feed_by_title
        feed = articles.select { _1.scraper == Scraper::NativeFeed && title_key(_1) }
        feed.reverse.to_h { [title_key(_1), _1] }
      end

      # +articles+ without +cards+, each feed item of +feed+ merged with the cards of its title.
      def fold_cards(feed, cards)
        by_title = cards.group_by { title_key(_1) }
        dropped = cards.to_set.compare_by_identity
        articles.reject { dropped.include?(_1) }.map do |article|
          folded = by_title[title_key(article)]
          folded && feed[title_key(article)].equal?(article) ? folded.reduce(article, :merge) : article
        end
      end

      # @return [Array(String, String), nil] host and squished title, nil without either
      def title_key(article)
        (@title_keys ||= {}.compare_by_identity).fetch(article) do
          title = StringUtil.squish(article.title)
          @title_keys[article] = ([article.url.host, title] unless title.to_s.empty? || article.url.nil?)
        end
      end

      def merged_copies
        titled = by_identity(articles.reject { read_more_title?(_1) })
        folded, rest = articles.partition { read_more_title?(_1) && titled.key?(identity.call(_1.url)) }
        fold_lone(by_identity(rest), by_identity(folded))
      end

      def by_identity(list) = list.group_by { identity.call(_1.url) }

      def fold_lone(groups, read_more)
        groups.map do |key, copies|
          merged = copies.reduce(:merge)
          lone = read_more[key]
          lone&.one? ? merged.merge(lone.first) : merged
        end
      end

      # Items the page marks as sponsored ({PageLinks#sponsored?}), whatever their source: a paid
      # post in the site's own feed is as sponsored as its card. Item text and URL paths are never read.
      def reject_sponsored!(page_links)
        return unless page_links

        tally_reject!('sponsored') { |article| page_links.call.sponsored?(article.url) }
      end

      def keep_only_http_urls!
        tally_reject!('bad_scheme') { |article| !VALID_SCHEMES.include?(article.url&.scheme) }
      end

      def reject_self_links!(base_url)
        source_identity = identity.call(base_url)
        tally_reject!('self_link') { |article| identity.call(article.url) == source_identity }
      end

      # Items link to the page's domain. A followed native feed's own items may also link to the feed's
      # domain (a podcast platform's episode pages) or be their own audio/video file, which hosted podcasts
      # serve from a third-party CDN; every other item keeps the rule.
      def reject_different_domain!(base_url, feed_url)
        page_domain = base_url.domain
        tally_reject!('different_domain') do |article|
          article.url.domain != page_domain && !followed_feed_exempt?(article, feed_url)
        end
      end

      # A followed feed's item is exempt when it links to the feed's domain, or when its URL is its own
      # audio/video file on any domain, whether the feed linked that file or the item is a link-less episode
      # that took the file as its URL ({Syndication::Parser#article}).
      def followed_feed_exempt?(article, feed_url)
        return false unless feed_url && article.scraper == Scraper::NativeFeed

        article.url.domain == feed_url.domain ||
          article.enclosures.any? { |enclosure| enclosure.media? && enclosure.url == article.url }
      end

      # Hard-exclude non-article destination classes (commerce/affiliate/utility chrome).
      # PathClassifier owns route facts; Cleanup owns feed-item admission.
      def reject_excluded_destinations!
        tally_reject!('excluded_destination') { |article| excluded_destination?(article.url) }
      end

      # A page-derived item whose URL lacks the article id the page's other items carry
      # ({LinkDestination::PermalinkFamily}) is a section, tag, landing or click-through link.
      def reject_stray_routes!
        paged = articles.select { |article| Scraper::PAGE_SCRAPERS.include?(article.scraper) }
        family = LinkDestination::PermalinkFamily.of(paged.map(&:url))
        paged = paged.to_set(&:object_id)
        tally_reject!('stray_route') { |article| paged.include?(article.object_id) && family.stray?(article.url) }
      end

      def excluded_destination?(url)
        facts = self.facts.call(url)
        return true if facts.high_confidence_junk_path || facts.high_confidence_utility_destination

        facts.utility_path && !facts.content_path && !facts.strong_post_suffix
      end

      # Drops untitled page-derived items and junk/unnatural titles — blanking a bad title would
      # hide bad extraction as "unknown" and admit empty items. A publisher-declared item may be
      # untitled (microblog feed posts) and is kept. {Article} collapses a blank title to nil.
      def reject_low_quality_titles!
        articles.reject! do |article|
          reason = title_reject_reason(article)
          tallies[reason] += 1 if reason
          reason
        end
      end

      def title_reject_reason(article)
        title = article.title
        if title.nil?
          'blank_title' if Scraper::PAGE_SCRAPERS.include?(article.scraper)
        else
          self.class.title_reject_reason(title, vocabulary:, classifier:)&.to_s
        end
      end

      def read_more_title?(article)
        article.title && junk_reason(article.title) == :cta
      end

      def tally_reject!(reason)
        articles.reject! do |article|
          next false unless yield(article)

          tallies[reason] += 1
          true
        end
      end
    end
  end
end
