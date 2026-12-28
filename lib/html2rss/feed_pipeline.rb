# frozen_string_literal: true

module Html2rss
  ##
  # Builds feeds from validated config through request, extraction, and rendering stages.
  #
  # {include:file:lib/html2rss/feed_pipeline/README.md}
  class FeedPipeline # rubocop:disable Metrics/ClassLength -- outcome + collect seams stay co-located
    # Surface categories whose shared guidance is appended to the empty-feed message.
    SURFACE_HINT_CATEGORIES = Set[:app_shell, :blocked_surface, :high_entropy_surface].freeze

    PipelineOutcome = Data.define(
      :response, :articles, :dedup_dropped, :selected_strategy, :attempt_count, :strategy_attempts,
      :admission_drops, :scrape_target, :entry_resolution, :feed_channel, :enrichment, :pages_read
    )

    # Auto-source tiers that read site-wide sources, skipped on rel=next follow-up pages.
    FOLLOW_UP_OFF_SCRAPERS = %i[native_feed wordpress_api sitemap].freeze

    Extraction = Data.define(:articles, :dedup_dropped, :admission_drops, :feed_channel, :enrichment, :pages_read)

    # Scrape-finished facts after request + extraction + dedup (before Channel/Status materialize).
    # selected_strategy: set on :auto success; nil otherwise.
    # attempt_count: auto attempts attempted; 0 outside :auto.
    # strategy_attempts: auto attempt hashes (with optional transport_meta); empty outside :auto.
    # feed_channel: channel facts of the native feed followed ({Syndication::ChannelFacts}); nil without one.
    # enrichment: {Enrichment} tally (empty when enrichment is off).
    # pages_read: rel=next pages the auto-source extracted when +max_pages+ was given or page 2 was followed (else 0).
    class PipelineOutcome
      # @param enrichment [Hash{Symbol => Integer}] defaults to an empty tally (enrichment off)
      # @param pages_read [Integer] defaults to 0 (no +max_pages+)
      # @param fields [Hash{Symbol => Object}] the remaining members
      # @option fields [Object] :articles the other members, as named above
      def initialize(enrichment: {}, pages_read: 0, **fields) = super
    end

    # What one response yields after extraction and dedup ({#extract}); its fields are the
    # {PipelineOutcome} fields of the same names.
    # articles: unique articles. dedup_dropped: articles removed by deduplication.
    # admission_drops: Cleanup drop tallies. feed_channel: the followed native feed's channel facts
    # ({Syndication::ChannelFacts}); nil without one. enrichment: {Enrichment} tally (empty when off).
    class Extraction
      # @param enrichment [Hash{Symbol => Integer}] defaults to an empty tally (enrichment off)
      # @param pages_read [Integer] defaults to 0 (no +max_pages+)
      # @param fields [Hash{Symbol => Object}] the remaining members
      # @option fields [Object] :articles the other members, as named above
      def initialize(enrichment: {}, pages_read: 0, **fields) = super
    end

    ##
    # Builds the empty-feed error with its guidance; the one owner of that composition rule.
    #
    # @param attempts [Array<Hash{Symbol => Object}>] tier attempt diagnostics
    # @param surface_category [Symbol, nil] Scraper surface classification
    # @param response [RequestService::Response, nil] the page that yielded nothing, outlined for the caller
    # @return [NoItemsError]
    def self.empty_feed_error(attempts:, surface_category: nil, response: nil)
      if SURFACE_HINT_CATEGORIES.include?(surface_category)
        surface = AutoSource::SurfaceCategory::MESSAGES.fetch(surface_category)
      end
      guidance = [surface, botasaurus_hint(attempts, surface)].compact.join(' ')
      dom_outline = response ? Curation::DomOutline.for_response(response, empty: true) : []
      NoItemsError.new(attempts:, surface_category:, guidance: guidance.empty? ? nil : guidance, dom_outline:)
    end

    # @param attempts [Array<Hash{Symbol => Object}>]
    # @param surface [String, nil] surface guidance already chosen
    # @return [String, nil]
    def self.botasaurus_hint(attempts, surface)
      return if surface&.include?('BOTASAURUS_SCRAPER_URL')

      RequestService::BotasaurusNotConfigured::EMPTY_FEED_HINT if attempts.any? { _1[:error_kind] == :environment }
    end
    private_class_method :botasaurus_hint

    ##
    # @param raw_config [Hash{Symbol => Object}] user-provided feed config
    # @param request_id [String, nil] the caller's correlation ID, sent on with every scraper request
    def initialize(raw_config, request_id: nil)
      @raw_config = raw_config
      @request_id = request_id
    end

    ##
    # Runs the pipeline once and returns scrape-finished outcome (before Channel/Status).
    # Used by {Curation::Capture} which needs the response body for SST selector derivation.
    #
    # @return [PipelineOutcome]
    def to_outcome
      config = Config.from_hash(raw_config, params: raw_config[:params])
      pipeline_outcome_for(config)
    end

    ##
    # Runs the pipeline once and returns scrape outcome plus {FeedResult} without a second fetch.
    #
    # @return [Array(PipelineOutcome, FeedResult)]
    def to_outcome_and_result
      config = Config.from_hash(raw_config, params: raw_config[:params])
      outcome = pipeline_outcome_for(config)
      [outcome, feed_result_for(config, outcome)]
    end

    ##
    # Runs the pipeline once and returns an opaque, Marshal-cacheable result.
    #
    # @return [Html2rss::FeedResult]
    def to_result
      config = Config.from_hash(raw_config, params: raw_config[:params])
      outcome = pipeline_outcome_for(config)
      feed_result_for(config, outcome)
    end

    # @api private Host seam for {AutoStrategy} (and single-strategy path).
    # @param config [Html2rss::Config]
    # @param strategy [Symbol]
    # @param resources [Html2rss::FeedPipeline::RuntimePolicy::Resources]
    # @param scrape_url [String, nil] effective fetch URL override for resolved targets
    # @return [Html2rss::RequestSession]
    def request_session_for(config, strategy:, resources:, scrape_url: nil)
      RequestSession.build(
        config:,
        strategy:,
        budget: resources.budget,
        policy: resources.policy,
        scrape_url:,
        request_id:
      )
    end

    # @api private Host seam for {AutoStrategy} (and single-strategy path).
    # @param config [Html2rss::Config]
    # @param response [Html2rss::RequestService::Response]
    # @param request_session [Html2rss::RequestSession]
    # @return [Extraction] unique articles with their dedup and admission drops and feed channel facts
    def extract(config:, response:, request_session:)
      collected, admission_drops, feed_channel, pages_read = collect_articles(config:, response:, request_session:)
      deduped = without_shared_categories(capped(Article::Deduplicator.new(without_tracking(collected)).call, config))
      enriched, enrichment = enrich(deduped, config:, request_session:)
      unique = with_url_dates(enriched, config.time_zone)
      Extraction.new(articles: unique, dedup_dropped: collected.size - deduped.size, admission_drops:, feed_channel:,
                     enrichment:, pages_read:)
    end

    # @api private Host seam for {AutoStrategy}: extracts a page fetched for another URL than the session's (a
    # resolved listing, a followed meta refresh) with a session built for that URL, so its follow-ups stay on its
    # own origin.
    # @param config [Html2rss::Config]
    # @param response [Html2rss::RequestService::Response]
    # @param strategy [Symbol]
    # @param resources [Html2rss::FeedPipeline::RuntimePolicy::Resources]
    # @param url [String] the URL the session is built for
    # @return [Extraction]
    def extract_at(config:, response:, strategy:, resources:, url: response.url.to_s)
      session = request_session_for(config, strategy:, resources:, scrape_url: url)
      session.remember!(response.url)
      extract(config:, response:, request_session: session)
    end

    # @api private Host seam for {AutoStrategy} (and single-strategy path): {#extract}, then {RefreshFollow} when
    # the page yielded no articles; each followed page is extracted with {#extract_at}.
    # @param config [Html2rss::Config]
    # @param response [Html2rss::RequestService::Response]
    # @param request_session [Html2rss::RequestSession]
    # @param strategy [Symbol]
    # @param resources [Html2rss::FeedPipeline::RuntimePolicy::Resources]
    # @return [Array(Html2rss::RequestService::Response, Extraction)] the page the articles came from (or the last
    #   one read) and its extraction
    def extract_following_refresh(config:, response:, request_session:, strategy:, resources:)
      extraction = extract(config:, response:, request_session:)
      RefreshFollow.new(request_session:, policy: resources.policy).call(response, extraction) do |followed|
        extract_at(config:, response: followed, strategy:, resources:)
      end
    end

    private

    attr_reader :raw_config, :request_id

    # The one owner of +limit+ across paths: selector, auto-source and syndication articles are capped together.
    def capped(articles, config)
      limit = config.auto_source&.dig(:limit)
      limit ? articles.first(limit) : articles
    end

    # The one owner of tracking-suffix removal on item URLs, for every path (HTML, selectors, feeds).
    # It runs before dedup and the cap, so a tracked, a direct and a wrapped copy of one link dedupe as one.
    # The guid hashes the url, so an item that carried a suffix gets a new guid once.
    def without_tracking(articles)
      articles.map do |article|
        url = article.url
        clean = url&.without_tracking_params
        clean.equal?(url) ? article : article.with_url(clean, follow_id: true)
      end
    end

    # The one owner of the item-wide category rule for every path: a category all items share is dropped.
    # A publisher's native feed states its own categories, so its items are left as they are.
    def without_shared_categories(articles)
      return articles if articles.any? { |article| article.scraper == AutoSource::Scraper::NativeFeed }

      kept = AutoSource::ArticleRules::Category.drop_shared(articles.map(&:categories))
      articles.zip(kept).map do |article, categories|
        categories == article.categories ? article : article.with_categories(categories)
      end
    end

    # Opt-in article-page metadata. Runs before {#with_url_dates} so a real article-page date wins over a URL date.
    def enrich(articles, config:, request_session:)
      return [articles, {}] unless (options = config.enrich)&.fetch(:article_metadata, false)

      result = Enrichment.call(
        articles, request_session:, max_fetches: options.fetch(:max_fetches, Enrichment::MAX_FETCHES)
      )
      [result.articles, result.tally]
    end

    # The single owner of the URL-path date fallback: it runs on the final articles, after cross-scraper
    # merge and dedup, so no earlier stage (card walk, merge, scoring) ever sees a URL date.
    def with_url_dates(articles, time_zone)
      articles.map do |article|
        next article if article.published_at

        date = AutoSource::ArticleRules::UrlDate.call(article.url, time_zone:)
        date ? article.with_published_at(date) : article
      end
    end

    def pipeline_outcome_for(config)
      plan = StrategyPlan.resolve(config.strategy)
      resources = RuntimePolicy.resources_for(config)
      if plan.is_a?(StrategyPlan::Auto)
        run_auto_pipeline(config, resources:)
      else
        run_pipeline_for_strategy(config, strategy: plan.strategy, resources:)
      end
    end

    # rubocop:disable-next Metrics/MethodLength -- fetch, refresh follow and outcome stay one sequence
    def run_pipeline_for_strategy(config, strategy:, resources:)
      request_session = request_session_for(config, strategy:, resources:)
      fetched = request_session.fetch_initial_response
      RequestService.check_entry_status!(fetched)
      response, extraction = extract_following_refresh(config:, response: fetched, request_session:, strategy:,
                                                       resources:)
      scrape_target = ScrapeTarget.from_config(config).followed(fetched, response)
      raise_empty_auto_source!(strategy:, response:) if config.auto_source && extraction.articles.empty?

      PipelineOutcome.new(
        response:, selected_strategy: nil, attempt_count: 0, strategy_attempts: [],
        scrape_target:, entry_resolution: nil, **extraction.to_h
      )
    end

    def raise_empty_auto_source!(strategy:, response:)
      raise self.class.empty_feed_error(
        attempts: [{ strategy:, items_count: 0, error_class: nil }],
        surface_category: empty_auto_source_surface(response), response:
      )
    end

    def empty_auto_source_surface(response)
      AutoSource::Assessment.surface_category_for(response:)
    end

    def run_auto_pipeline(config, resources:)
      AutoStrategy.new(
        strategies: AutoStrategy::CHAIN,
        budget: resources.budget,
        pipeline: self,
        config:,
        resources:
      ).call
    end

    def collect_articles(config:, response:, request_session:)
      selector, selector_drops = selector_articles(config:, response:, request_session:)
      auto, auto_drops, feed_channel, pages_read = auto_source_articles(config:, response:, request_session:)
      articles, filter_drops = config.filters.apply(selector + auto)
      drops = [selector_drops, auto_drops, filter_drops].reduce { |left, right| merge_tallies(left, right) }
      [articles, drops, feed_channel, pages_read]
    end

    # @return [Array(Array<Html2rss::Article>, Hash{String => Integer})] articles and unlinked-item drop tallies
    def selector_articles(config:, response:, request_session:)
      return [[], {}] unless (selectors = config.selectors)
      return [[], {}] if response.feed_response?

      page_responses = request_session.page_responses(
        response,
        pagination_config: selectors.dig(:items, :pagination)
      )
      collect_selector_pages(selector_engines(page_responses, selectors, config, response))
    end

    # One page language for every page: the first response's, as the channel and auto-source read it.
    def selector_engines(page_responses, selectors, config, first_response)
      vocabulary = Vocabulary[Channel.language_for(first_response, config.channel)]
      page_responses.lazy.map { |page| Selectors.new(page, selectors:, time_zone: config.time_zone, vocabulary:) }
    end

    # Stops at the first empty page after articles were found; drop tallies sum over the pages read.
    def collect_selector_pages(engines)
      articles = []
      drops = Hash.new(0)
      engines.each do |engine|
        page_articles = engine.articles
        engine.admission_drops.each { |reason, count| drops[reason] += count }
        break if page_articles.empty? && articles.any?

        articles.concat(page_articles)
      end
      [articles, drops]
    end

    # @return [Array(Array<Html2rss::Article>, Hash{String => Integer}, Html2rss::Syndication::ChannelFacts, Integer)]
    #   articles, drop tallies, native feed channel, and pages read (0 unless +max_pages+ given or page 2 followed)
    def auto_source_articles(config:, response:, request_session:)
      return [[], {}, nil, 0] unless (auto_source = config.auto_source)
      return [*syndication_articles(response), 0] if response.feed_response?

      sources = read_auto_source_pages(response, config, request_session)
      drops = sources.map(&:admission_drops).reduce { |left, right| merge_tallies(left, right) }
      [sources.flat_map(&:articles), drops, sources.first.feed_channel, pages_read_for(sources, auto_source)]
    end

    # Pages read when the run asked for pages (+max_pages+ given) or followed rel=next on its own; else 0.
    def pages_read_for(sources, auto_source)
      auto_source[:max_pages] || sources.size > 1 ? sources.size : 0
    end

    # One {AutoSource} per page read: {AutoSource::DEFAULT_MAX_PAGES} unless +auto_source.max_pages+ says otherwise.
    # Page 2 is only fetched when page 1 left the total under +limit+ (the pager is lazy). Stops at +limit+
    # articles or the first follow-up page that adds none. Follow-up pages run the page scrapers only: the feed,
    # WordPress and sitemap tiers read site-wide sources that page 1 already read. A follow-up page that cannot be
    # fetched (transport failure, refusal, policy denial, an https to http downgrade) ends the walk with one
    # warning and keeps the earlier pages, but only when they hold articles: otherwise the failure raises as ever.
    # Extraction of a follow-up page is rescued by the same classes only; its scrapers fetch nothing.
    def read_auto_source_pages(response, config, request_session)
      vocabulary = Vocabulary[Channel.language_for(response, config.channel)]
      sources = []
      pages = auto_source_pages(response, config.auto_source, request_session)
      walk_auto_source_pages(pages, sources, config.auto_source) do |page|
        page_source(page, config, request_session, vocabulary, first: sources.empty?)
      end
    rescue FetchError, BlockedError, RequestService::UnsupportedUrlScheme => error
      keep_pages_read(sources, response, error)
    end

    # Re-raises +error+ unless an earlier page gave articles; else logs it and keeps the pages read.
    def keep_pages_read(sources, response, error)
      raise error unless sources.any? { |source| source.articles.any? }

      log_page_failure(response, error, page: sources.size + 1)
      sources
    end

    def walk_auto_source_pages(pages, sources, auto_source)
      pages.each do |page|
        source = yield(page)
        break if sources.any? && source.articles.empty?

        sources << source
        break if limit_reached?(sources, auto_source)
      end
      sources
    end

    def log_page_failure(response, error, page:)
      Log.event(
        :warn, 'auto_source.page_failed',
        host: response.url.host, page:, error_class: error.class.name,
        message: "#{self.class}: page #{page} not read (#{error.class}); keeping the #{page - 1} earlier page(s)"
      )
    end

    def limit_reached?(sources, auto_source)
      sources.sum { |source| source.articles.size } >= auto_source.fetch(:limit)
    end

    def page_source(page, config, request_session, vocabulary, first:)
      options = first ? config.auto_source : follow_up_options(config.auto_source)
      AutoSource.new(page, options, request_session:, vocabulary:, time_zone: config.time_zone)
    end

    # The one pager walks the rel=next chain. The implicit default is best effort: capped at the session's request
    # ceiling and silent when the budget is spent. An explicit +max_pages+ keeps the pager's warnings.
    def auto_source_pages(response, auto_source, request_session)
      pagination = if (max_pages = auto_source[:max_pages])
                     { max_pages: }
                   else
                     { max_pages: [AutoSource::DEFAULT_MAX_PAGES, request_session.max_requests].min, best_effort: true }
                   end
      request_session.page_responses(response, pagination_config: pagination)
    end

    def follow_up_options(auto_source)
      scraper = auto_source.fetch(:scraper) # deep-merged with the defaults: every scraper key is present
      off = FOLLOW_UP_OFF_SCRAPERS.to_h { |name| [name, scraper.fetch(name).merge(enabled: false)] }
      auto_source.merge(scraper: scraper.merge(off))
    end

    # The one owner of tally merging (Cleanup reason → count) across selector and auto-source pages.
    def merge_tallies(left, right)
      left.merge(right) { |_reason, a, b| a + b }
    end

    # A feed response (direct feed URL or entry-resolved feed) skips {AutoSource}; {#extract} applies +limit+.
    def syndication_articles(response)
      feed = Syndication::Parser.parse_response(response)
      articles = feed.articles.map { |hash| Article.new(**hash, scraper: AutoSource::Scraper::NativeFeed) }
      [articles, {}, feed.channel]
    end

    def feed_result_for(config, outcome) # rubocop:disable Metrics/MethodLength, Metrics/AbcSize
      channel = Channel.from_response(outcome.response, overrides: config.channel, feed: outcome.feed_channel)
      status = Status.build(
        articles: outcome.articles,
        dedup_dropped: outcome.dedup_dropped,
        selected_strategy: outcome.selected_strategy,
        attempt_count: outcome.attempt_count,
        strategy_attempts: outcome.strategy_attempts,
        admission_drops: outcome.admission_drops,
        scrape_target: outcome.scrape_target,
        entry_resolution: outcome.entry_resolution, enrichment: outcome.enrichment,
        pages_read: outcome.pages_read
      )
      FeedResult.new(channel:, articles: outcome.articles, status:, stylesheets: config.stylesheets)
    end
  end
end
