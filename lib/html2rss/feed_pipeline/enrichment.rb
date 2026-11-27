# frozen_string_literal: true

module Html2rss
  class FeedPipeline
    ##
    # Opt-in feed-build step and the single owner of "metadata from an article page": for items missing
    # +published_at+, +author+ or +image+ it fetches the item's own page and fills only those fields from the
    # page's JSON-LD and meta tags; a date also comes from {AutoSource::ArticleRules::PageDate} markup and must
    # pass {AutoSource::ArticleRules::Date.parse_datetime}. Listing values are never overwritten; body text and
    # description are never read.
    #
    # Fetches go through a {RequestSession} sub-allowance, so strategy, policy (same-origin rule, network guard,
    # response size cap) and headers match the listing fetch. The allowance is separate from the listing
    # budget, so one build makes at most {MAX_TOTAL_REQUESTS} requests: the listing budget
    # ({RequestService::Policy::MAX_REQUESTS_CEILING}) plus {MAX_FETCHES}. A blocked or failed fetch leaves the
    # item unchanged and is counted; enrichment never fails the build.
    class Enrichment # rubocop:disable Metrics/ClassLength -- fetch, parse and fill share one owner
      # Hard maximum and default number of article fetches per feed build.
      MAX_FETCHES = 10
      # Upper bound on requests one build can make: listing budget plus the enrichment allowance.
      MAX_TOTAL_REQUESTS = RequestService::Policy::MAX_REQUESTS_CEILING + MAX_FETCHES
      # Per field an article page can supply: how to read it from an article and how to set it.
      FIELDS = {
        published_at: [lambda(&:published_at), ->(article, value) { article.with_published_at(value) }],
        author: [lambda(&:author), ->(article, value) { article.with_author(value) }],
        image: [lambda(&:image), ->(article, value) { article.with_image(value) }]
      }.freeze
      # Schema.org keys that are weaker sources than a Thing's own author and datePublished.
      WEAK_KEYS = %i[publisher hiringOrganization organizer datePosted dateCreated uploadDate].freeze
      # Schema.org types that are the page's article rather than a related item.
      ARTICLE_TYPES = Set['Article', 'NewsArticle', 'BlogPosting'].freeze
      # Meta tag keys per field, in precedence order.
      META_KEYS = {
        author: %w[article:author author],
        image: %w[og:image]
      }.freeze
      # Result of one run. +tally+ keys: enriched (items that gained a field), enrich_failed (fetches that
      # failed or were blocked, including cross-origin skips), enrich_skipped_cross_origin (the policy-denied subset).
      Result = Data.define(:articles, :tally)

      class << self
        ##
        # @param articles [Array<Html2rss::Article>] deduplicated articles
        # @param request_session [Html2rss::RequestSession] the listing session (strategy and policy are reused)
        # @param max_fetches [Integer] article fetch cap, capped at {MAX_FETCHES}
        # @return [Result] the articles (unchanged ones kept in place) and the enrichment tally
        def call(articles, request_session:, max_fetches: MAX_FETCHES)
          cap = [max_fetches, MAX_FETCHES].min
          new(request_session.with_budget_allowance(cap), cap).call(articles)
        end
      end

      # @param session [Html2rss::RequestSession] session with the enrichment request allowance
      # @param cap [Integer] maximum article fetches
      def initialize(session, cap)
        @session = session
        @cap = cap
        @tally = {}
      end

      # @param articles [Array<Html2rss::Article>]
      # @return [Result]
      def call(articles)
        budget = @cap
        enriched = articles.map do |article|
          next article unless budget.positive? && candidate?(article)

          budget -= 1
          enrich(article)
        end
        Result.new(articles: enriched, tally: @tally)
      end

      private

      def candidate?(article)
        article.url && FIELDS.each_value.any? { |read, _| read.call(article).nil? }
      end

      def enrich(article)
        response = fetch(article.url)
        return failed(article) unless page?(response)

        fill(article, page_metadata(response))
      rescue RequestService::CrossOriginFollowUpDenied
        count(:enrich_skipped_cross_origin)
        failed(article)
      rescue Html2rss::Error, JSON::ParserError
        failed(article)
      end

      # Sets only the fields the article lacks; counts the article when any was set.
      def fill(article, found)
        filled = FIELDS.reduce(article) do |current, (field, (read, write))|
          read.call(current).nil? && found[field] ? write.call(current, found.fetch(field)) : current
        end
        count(:enriched) unless filled.equal?(article)
        filled
      end

      def count(key)
        @tally[key] = @tally.fetch(key, 0) + 1
      end

      def failed(article)
        count(:enrich_failed)
        article
      end

      def fetch(url)
        @session.follow_up(url:, relation: :auto_source, origin_url: @session.url)
      end

      def page?(response)
        response.successful? && response.html_response?
      end

      def page_metadata(response)
        document = response.parsed_body
        things = jsonld_things(document, response.url)
        dated = { published_at: published_value(things, document) }
        META_KEYS.keys.each_with_object(dated) do |field, found|
          found[field] = jsonld_value(things, field) || meta_value(document, field, response.url)
        end
      end

      # The first plausible date: the article Things' datePublished, then the page's published meta and markup.
      def published_value(things, document)
        texts = things.map { _1.published_at.to_s } + AutoSource::ArticleRules::PageDate.candidates(document)
        texts.lazy.filter_map { AutoSource::ArticleRules::Date.parse_datetime(_1, time_zone: nil, now: Time.now) }.first
      end

      # The page's own article Things, best first: the Thing whose url matches the page, then article-typed
      # ones, then document order. Each Thing is built without the weaker sources {WEAK_KEYS} (Thing#author
      # would fall back to publisher; Thing#published_at to posted, created or upload dates).
      def jsonld_things(document, url)
        things = document.css('script[type="application/ld+json"]').flat_map { thing_objects(_1) }
                         .map { AutoSource::Scraper::Schema::Thing.new(_1.except(*WEAK_KEYS), url:) }
        things.group_by { thing_rank(_1, url) }.sort.flat_map(&:last)
      end

      def thing_objects(script)
        schema = AutoSource::Scraper::Schema
        schema.from_script(script).select { schema.scraper_for_schema_object(_1) == schema::Thing }
      rescue JSON::ParserError
        []
      end

      def thing_rank(thing, page_url)
        return 0 if comparable(thing.url) == comparable(page_url)

        types = AutoSource::Scraper::Schema.normalize_types(thing.schema_object[:@type])
        types.intersect?(ARTICLE_TYPES) ? 1 : 2
      end

      def comparable(url) = url.to_s.chomp('/')

      def jsonld_value(things, field)
        things.each do |thing|
          value = thing_value(thing, field).to_s.strip
          return value unless value.empty?
        end
        nil
      end

      def thing_value(thing, field) = field == :author ? thing.author : thing.image

      def meta_value(document, field, base)
        META_KEYS.fetch(field).each do |key|
          value = document.at_css("meta[property='#{key}'], meta[name='#{key}']")&.[]('content').to_s.strip
          next if value.empty? || (field == :author && value.include?('://'))

          return field == :image ? Url.from_relative(value, base).to_s : value
        end
        nil
      end
    end
  end
end
