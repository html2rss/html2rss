# frozen_string_literal: true

module Html2rss
  module Curation
    ##
    # Analyzes a URL and produces a durable feed config: items selector + metadata.
    #
    # Fetches via {FeedPipeline} (including AutoStrategy for +:auto+), extracts articles,
    # derives reusable items CSS selectors from SST segments, and infers directory catalog metadata.
    #
    # {include:file:lib/html2rss/curation/capture/README.md}
    class Capture # rubocop:disable Metrics/ClassLength -- segment strategies + CSS trim stay co-located
      LEADING_TRIM_TAGS = %w[html body].freeze
      private_constant :LEADING_TRIM_TAGS

      # Packaged YAML language server modeline.
      SCHEMA_MODELINE = '# yaml-language-server: $schema=https://raw.githubusercontent.com/html2rss/html2rss/refs/heads/master/schema/html2rss-config.schema.json'

      # Ordered Segmenter strategies tried until the items selector quality gate passes.
      SEGMENT_STRATEGIES = %i[list cluster semantic].freeze

      # Minimum matched segment/article pairs required to emit an items selector.
      MIN_SELECTOR_MATCHES = 2
      # Draft emitted instead of an items selector when auto-source yields more usable items: no selectors, and
      # +segment_strategy+ +:auto_source+ names it so callers see which draft they got. The config carries the
      # request's own +auto_source+ settings ({#auto_source_overrides}).
      AUTO_SOURCE_DRAFT = [{}.freeze, :auto_source].freeze
      private_constant :AUTO_SOURCE_DRAFT
      # Start of a class usable verbatim after +.+ in an items selector.
      CSS_IDENTIFIER_START = /\A-?[_a-zA-Z]/
      # A character that needs escaping in a class selector (utility classes such as +md:p-4+ or +[&_a]:x+).
      CSS_NON_IDENTIFIER_CHAR = /[^\w-]/
      # Directory topic inferred from the url and title, in priority order (the first two matches win).
      TOPIC_PATTERNS = {
        'tech' => /tech|developer|software|cloud|api|compute|ai|data|model|hardware|cyber/,
        'security' => /security|vulnerab|advis|threat|breach|cve|cert|patch/,
        'science' => /science|space|astron|physics|bio|research|institut|discover|nature/,
        'energy' => /energy|wind|solar|power|grid|renewab|oil|gas|hydro/,
        'finance' => /financ|bank|invest|monetary|market|regulat|treasury|econom/,
        'civic' => /govern|policy|council|parliament|court|treaty|public/,
        'environment' => /climat|environ|planet|sustainab|carbon|ecolog|earth/,
        'consumer' => /consum|recall|safety|rating|test|product/,
        'travel' => /travel|touris|destination|trip|flight|hotel|transit|rail/,
        'sports' => /sport|olympic|racing|football|soccer|tennis|game/,
        'health' => /health|medic|pharma|hospital|disease|patient/,
        'education' => /educat|universit|school|student|academi|learn/,
        'transport' => /transport|traffic|automotive|vehicle|train|bus/
      }.freeze

      CHANNEL_TIME_ZONE = 'UTC'
      private_constant :CHANNEL_TIME_ZONE

      # Request keys {Capture.build} forwards to {Config::AutoSourceRequest}.
      REQUEST_KEYS = %i[
        items_selector limit max_pages local_file_path max_redirects max_requests total_timeout_seconds request
      ].freeze
      private_constant :REQUEST_KEYS

      Options = Data.define(:topics, :title, :summary, :force, :enhance, :id, :directory)

      ##
      # Capture-only inputs; every member is optional.
      class Options
        # Value of each member the caller leaves out.
        DEFAULTS = { topics: nil, title: nil, summary: nil, force: false, enhance: nil, id: nil,
                     directory: false }.freeze

        # @param options [Hash{Symbol => Object}] see the options below
        # @option options [Array<String>, nil] :topics directory topics override
        # @option options [String, nil] :title title override
        # @option options [String, nil] :summary summary override
        # @option options [Boolean] :force whether to ignore native feed detection
        # @option options [Boolean, nil] :enhance +false+ turns enhance off (default on)
        # @option options [String, nil] :id +registry.id+ override (default: {FeedsDirectory::FeedId.default})
        # @option options [Boolean] :directory emit +directory.topics+ and +directory.summary+;
        #   implied by +topics+ or +summary+
        # @raise [Html2rss::InvalidOption] when +topics+ holds a value outside {Config::Validator::DIRECTORY_TOPICS}
        # @raise [FeedsDirectory::InvalidId] when +id+ is not a usable +registry.id+
        def initialize(**options)
          options = DEFAULTS.merge(options)
          id, topics = options.values_at(:id, :topics)
          FeedsDirectory::Feed.valid_id!(id) unless id.nil?
          unknown = Array(topics).reject { |topic| Config::Validator::DIRECTORY_TOPICS.include?(topic) }
          unless unknown.empty?
            raise InvalidOption,
                  "Unknown directory topics: #{unknown.join(', ')}. " \
                  "Allowed: #{Config::Validator::DIRECTORY_TOPICS.to_a.join(', ')}"
          end

          super
        end

        ##
        # @return [Boolean] whether the caller asked for catalog metadata
        def directory_metadata?
          directory || !topics.nil? || !summary.nil?
        end
      end

      CaptureResult = Data.define(
        :config, :yaml, :articles_count, :channel_title, :has_selectors, :segment_strategy,
        :admission_drops, :selected_strategy, :inferred_topics, :native_feed, :suggested_channel_url,
        :candidates, :pages_read, :dom_outline
      )

      ##
      # Result of a capture operation (config plus quality meta).
      class CaptureResult
        # rubocop:disable Metrics/ParameterLists
        ##
        # @param config [Hash]
        # @param articles_count [Integer]
        # @param channel_title [String]
        # @param has_selectors [Boolean]
        # @param segment_strategy [Symbol] the derivation that drafted the config; +:auto_source+ when it drafts
        #   +auto_source+ instead of +selectors+
        # @param yaml [String, nil]
        # @param admission_drops [Hash]
        # @param selected_strategy [Symbol, nil]
        # @param inferred_topics [Array<String>]
        # @param native_feed [String, nil]
        # @param suggested_channel_url [String, nil]
        # @param candidates [Hash{Symbol=>Array}, nil] ranked selector buckets from {SelectorCandidates}
        # @param pages_read [Integer] rel=next pages the run extracted when +max_pages+ was given (else 0)
        # @param dom_outline [Array<Hash>] {DomOutline} of the page; empty unless no items selector candidate was
        #   derived (+segment_strategy+ +:default+)
        def initialize(config:, articles_count:, channel_title:, has_selectors:, segment_strategy:, # rubocop:disable Metrics/MethodLength
                       yaml: nil, admission_drops: {}, selected_strategy: nil, inferred_topics: [], native_feed: nil,
                       suggested_channel_url: nil, candidates: nil, pages_read: 0, dom_outline: [])
          super(
            config:,
            yaml: yaml || "#{SCHEMA_MODELINE}\n#{Config.to_yaml(config)}",
            articles_count:,
            channel_title:,
            has_selectors:,
            segment_strategy:,
            admission_drops:,
            selected_strategy:,
            inferred_topics:,
            native_feed:,
            suggested_channel_url:,
            candidates: candidates || SelectorCandidates.empty,
            pages_read:,
            dom_outline:
          )
        end
        # rubocop:enable Metrics/ParameterLists

        ##
        # @return [Boolean] whether first-party RSS was detected
        def native_feed?
          !native_feed.nil?
        end
      end

      class << self
        ##
        # Analyzes a URL and builds a reusable feed config.
        #
        # @param url [String] source page URL
        # @param strategy [Symbol] request strategy (+:auto+, +:default+, +:botasaurus+)
        # @option options [String, nil] :items_selector optional selector hint
        # @option options [Array<String>, nil] :topics optional directory topics override
        # @option options [String, nil] :title optional title override
        # @option options [String, nil] :summary optional summary override
        # @option options [Boolean] :force whether to ignore native feed detection
        # @option options [Boolean, nil] :enhance +false+ turns enhance off (default on)
        # @option options [String, nil] :id +registry.id+ override (default: derived from the url)
        # @option options [Boolean] :directory emit +directory.topics+ and +directory.summary+
        # @option options [Integer, nil] :max_redirects optional redirect limit override
        # @option options [Integer, nil] :max_requests optional request budget override
        # @option options [Integer, nil] :total_timeout_seconds optional wall-clock bound (seconds) for the whole
        #   request chain, including every +:auto+ fallback hop (shared budget, not per hop)
        # @option options [Integer, nil] :limit max articles to keep
        # @option options [Integer, nil] :max_pages rel=next pages the capture run reads, first included (default 1)
        # @option options [String, nil] :local_file_path optional local HTML file path
        # @return [CaptureResult]
        def build(url, strategy: :auto, **)
          new(url, strategy:, **).build
        end
      end

      ##
      # @param url [String] source page URL
      # @param strategy [Symbol] request strategy
      # @option options [String, nil] :items_selector optional selector hint
      # @option options [Integer, nil] :limit max articles to keep
      # @option options [String, nil] :local_file_path optional local HTML file path
      # @option options [Integer, nil] :max_redirects optional redirect limit override, emitted into the draft +request+
      # @option options [Integer, nil] :max_requests optional request budget override, emitted into the draft +request+
      # @option options [Integer, nil] :total_timeout_seconds optional wall-clock bound for the request chain, emitted
      #   into the draft +request+
      # @option options [Hash, nil] :request config +request+ hash (e.g. botasaurus); runtime only, never emitted
      #   (its limit keys excepted)
      # @option options [Array<String>, nil] :topics see {Options}
      # @option options [String, nil] :title see {Options}
      # @option options [String, nil] :summary see {Options}
      # @option options [Boolean, nil] :force see {Options}
      # @option options [Boolean, nil] :enhance see {Options}
      # @option options [String, nil] :id see {Options}
      # @option options [Boolean, nil] :directory see {Options}
      def initialize(url, strategy: :auto, **options)
        @strategy = strategy
        @request = Config::AutoSourceRequest.from_shortcut(url, strategy:, **options.slice(*REQUEST_KEYS))
        @options = Options.new(**options.slice(*Options.members))
        @url = url
      end

      ##
      # Runs the capture pipeline.
      #
      # @return [CaptureResult]
      def build # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
        outcome = FeedPipeline.new(raw_config).to_outcome
        selectors, segment_strategy, candidates = draft_selectors(outcome)
        selectors = paginated(selectors)
        ch_title = @options.title || channel_title_from(outcome.response)
        id = feed_id
        topics = directory_topics(ch_title)
        native_feed = probe_native_feed(outcome.response) unless @options.force

        config = {
          registry: ({ id: } if id),
          directory: build_directory(ch_title || id, topics),
          channel: build_channel(outcome.response, ch_title),
          selectors: selectors.empty? ? nil : selectors,
          auto_source: (auto_source_overrides if segment_strategy == :auto_source),
          **strategy_stamp(outcome),
          **request_overlay
        }.compact

        CaptureResult.new(
          config:,
          articles_count: outcome.articles.size,
          channel_title: ch_title,
          has_selectors: !selectors.empty?,
          segment_strategy:,
          admission_drops: outcome.admission_drops,
          selected_strategy: outcome.selected_strategy,
          inferred_topics: topics,
          native_feed:,
          suggested_channel_url: suggested_channel_url(outcome),
          candidates:,
          pages_read: pages_read(outcome),
          dom_outline: DomOutline.for_response(outcome.response, empty: segment_strategy == :default)
        )
      end

      private

      # Identity is decided here, so every destination (configs repo, local feeds directory, apply save) shares one id.
      # @return [String, nil] nil when the url yields no usable default id (no host, dot segments)
      def feed_id
        return @options.id if @options.id

        id = FeedsDirectory::FeedId.default(@url)
        id if Config::Validator.registry_id?(id)
      end

      def directory_topics(title)
        return [] unless @options.directory_metadata?

        @options.topics || infer_topics("#{@url} #{title}")
      end

      def build_directory(title, topics)
        return unless @options.directory_metadata?

        summary_text = @options.summary || "#{title} updates and announcements."
        { topics: topics.take(2), title:, summary: summary_text[0, 160] }.compact
      end

      def probe_native_feed(response)
        Syndication::Discovery.native_feed_url(response:, request_session: discovery_session)&.to_s
      rescue Html2rss::Error
        nil
      end

      def discovery_session
        config = Config.from_hash(raw_config)
        resources = FeedPipeline::RuntimePolicy.resources_for(config)
        strategy = FeedPipeline::StrategyPlan.concrete_for_diagnostic(@strategy)
        RequestSession.build(
          config:,
          strategy:,
          budget: resources.budget,
          policy: resources.policy
        )
      end

      def infer_topics(text)
        t = text.to_s.downcase
        inferred = TOPIC_PATTERNS.filter_map { |topic, pattern| topic if pattern.match?(t) }
        inferred.empty? ? ['news'] : inferred.first(2)
      end

      def strategy_stamp(outcome)
        concrete = outcome.selected_strategy || concrete_request_strategy
        return {} if concrete.nil? || concrete == :auto

        { strategy: concrete }
      end

      def concrete_request_strategy
        plan = FeedPipeline::StrategyPlan.resolve(@strategy)
        plan.is_a?(FeedPipeline::StrategyPlan::Concrete) ? plan.strategy : nil
      end

      def raw_config
        @raw_config ||= @request.to_config.tap do |config|
          config[:strategy] = :local_file if @request.local_file_path
          # The selector draft paginates only on an explicit +max_pages+, so a capture without one reads page 1 only:
          # the counted items and the auto-source comparison then match what the draft would read.
          config[:auto_source] = config[:auto_source].merge(max_pages: 1) unless @request.max_pages
        end
      end

      # The draft's +request+ section: the limits the caller set explicitly (the saved feed needs them to fetch
      # what this capture fetched) plus the local file path. The rest of the runtime +request+ hash stays out.
      def request_overlay
        local = @request.local_file_path
        request = (raw_config[:request] || {}).slice(*Config::RequestControls::REQUEST_KEYS)
        request[:local_file_path] = local if local
        { strategy: (:local_file if local), request: (request unless request.empty?) }.compact
      end

      # Pages are reported only when the caller asked for them; the default run reads page 1 and reports none.
      def pages_read(outcome) = @request.max_pages ? outcome.pages_read : 0

      # The saved feed reads the pages the capture derived its selectors from (rel_next, the pager default).
      def paginated(selectors)
        return selectors unless selectors[:items] && @request.max_pages.to_i > 1

        selectors.merge(items: selectors[:items].merge(pagination: { max_pages: @request.max_pages }))
      end

      # @return [Array(Hash, Symbol, nil, Hash)] selectors, segment strategy, candidate buckets
      def derive_selectors(response, articles)
        return [*hint_selectors, SelectorCandidates.empty] if @request.items_selector
        return [{}, nil, SelectorCandidates.empty] unless response.html_response?
        return [*default_selectors, SelectorCandidates.empty] if articles.empty?

        vocabulary = page_vocabulary(response)
        sst = Html::SST::Normalizer.call(response.body, vocabulary:)
        return [*default_selectors, SelectorCandidates.empty] unless sst

        select_enhance_selectors(sst, articles, vocabulary)
      end

      # @return [Array(Hash, Symbol, nil, Hash)] the derived draft, or the auto_source draft when that reads more
      def draft_selectors(outcome)
        selectors, segment_strategy, candidates = derive_selectors(outcome.response, outcome.articles)
        selectors, segment_strategy = AUTO_SOURCE_DRAFT if auto_source_outyields?(outcome, selectors, segment_strategy)
        [selectors, segment_strategy, candidates]
      end

      # Hand selectors are the escape hatch: the draft yields to auto-source when auto-source reads strictly more
      # usable items off the same page. A hint is the caller's choice, and a +max_pages+ run reads more pages than
      # the selector draft evaluates, so neither is compared.
      def auto_source_outyields?(outcome, selectors, segment_strategy)
        return false if selectors.empty? || segment_strategy == :hint || outcome.pages_read > 1

        vocabulary = page_vocabulary(outcome.response)
        auto_count = usable_count(outcome.articles, vocabulary)
        auto_count.positive? && auto_count > usable_count(selector_articles(outcome.response, selectors, vocabulary),
                                                          vocabulary)
      end

      # The page language's scope, read once per capture as the scrape reads it.
      def page_vocabulary(response) = @page_vocabulary ||= Vocabulary[Channel.language_for(response)]

      # The +auto_source+ settings the request sets beyond {AutoSource::DEFAULT_CONFIG} (+limit+, +max_pages+, ...):
      # the draft must read the page as this capture did.
      def auto_source_overrides = non_default(@request.to_config[:auto_source], AutoSource::DEFAULT_CONFIG)

      def non_default(config, defaults)
        config.each_with_object({}) do |(key, value), overrides|
          default = defaults[key]
          if value.is_a?(Hash) && default.is_a?(Hash)
            nested = non_default(value, default)
            overrides[key] = nested unless nested.empty?
          elsif value != default
            overrides[key] = value
          end
        end
      end

      def selector_articles(response, selectors, vocabulary)
        Selectors.new(response, selectors:, time_zone: CHANNEL_TIME_ZONE, vocabulary:).articles
      end

      # Linked articles whose title passes admission ({AutoSource::Cleanup.title_reject_reason}), so a calendar
      # day or year does not count.
      def usable_count(articles, vocabulary)
        articles.count do |article|
          article.linked? && AutoSource::Cleanup.title_reject_reason(article.title, vocabulary:).nil?
        end
      end

      def hint_selectors
        [{ items: { selector: @request.items_selector, enhance: enhance? } }, :hint]
      end

      def default_selectors
        [{ items: { selector: Selectors::DEFAULT_ITEMS_SELECTOR, enhance: enhance? } }, :default]
      end

      def select_enhance_selectors(sst, articles, vocabulary)
        evidence = collect_items_evidence(sst, articles, vocabulary)
        candidates = SelectorCandidates.call(items_evidence: evidence, min_matches: MIN_SELECTOR_MATCHES)
        top = candidates[:items].first
        return [*default_selectors, candidates] unless top

        strategy = evidence.find { |entry| entry[:selector] == top[:selector] }&.fetch(:strategy)
        items = { selector: top[:selector], enhance: top[:enhance] }
        [{ items: }, strategy, candidates]
      end

      def collect_items_evidence(sst, articles, vocabulary)
        link_resolver = AutoSource::Scoring::LinkResolver.new(@url, vocabulary:)
        enhance = enhance?

        SEGMENT_STRATEGIES.flat_map do |strategy|
          segments = AutoSource::Segmenter.call(
            sst, base_url: @url, strategy:, link_resolver:
          )
          matched = match_segments_to_articles(segments, articles)
          next [] if matched.size < MIN_SELECTOR_MATCHES

          items_evidence_for(matched, strategy:, enhance:, vocabulary:)
        end
      end

      def items_evidence_for(matched, strategy:, enhance:, vocabulary:)
        roots = lift_heading_link_roots(matched.map { |pair| pair[:segment].root_node }, vocabulary)
        selector_variants_for(roots).map do |kind, selector|
          { selector:, enhance:, strategy:, kind:, match_count: matched.size, roots: }
        end
      end

      def selector_variants_for(roots)
        [
          [:shared_class, shared_class_items_selector(roots)],
          [:unique_tag, unique_tag_items_selector(roots)],
          [:path, path_items_selector(roots)]
        ].filter_map { |kind, selector| [kind, selector] if selector }
      end

      # Feed and structured articles keep the URL their source declared, which may differ from the page
      # link by params only one side carries; {Url#same_article?} owns that rule.
      def match_segments_to_articles(segments, articles)
        linked = articles.select(&:url)

        segments.filter_map do |segment|
          next unless segment.primary_link

          article = find_matching_article(segment, linked)
          { segment:, article: } if article
        end
      end

      def find_matching_article(segment, articles)
        return unless (link = Url.resolve_web(segment.primary_link.attrs.href, @url, web_only: false))

        articles.find { |article| link.same_article?(article.url) }
      end

      def lift_heading_link_roots(roots, vocabulary)
        enclosed = enclosed_root_counts(roots)
        roots.map { |root| lift_heading_link_root(root, enclosed, vocabulary) }
      end

      def lift_heading_link_root(root, enclosed, vocabulary)
        return root unless heading_or_inner_title_link?(root)

        walk_usable_card(root, Html::SST::Index.for_node!(root), enclosed, vocabulary)
      end

      def walk_usable_card(root, index, enclosed, vocabulary)
        candidate = root
        index.each_ancestor(root) do |parent|
          break unless Html::Navigator.usable_card_parent?(parent, vocabulary:)
          # The walked-from root is itself tallied under every ancestor, so more than one means another root.
          break if enclosed[parent] > 1

          candidate = parent
        end
        candidate
      end

      # Identity-keyed tally of how many distinct roots each node is, or strictly encloses, so the
      # card walk answers "does this ancestor hold another root?" without rescanning all roots.
      def enclosed_root_counts(roots)
        tally = Hash.new(0).compare_by_identity
        roots.uniq(&:object_id).each do |root|
          tally[root] += 1
          count_enclosing_ancestors(root, tally)
        end
        tally
      end

      def count_enclosing_ancestors(root, tally)
        Html::SST::Index.for_node!(root).each_ancestor(root) { |ancestor| tally[ancestor] += 1 }
      end

      def heading_or_inner_title_link?(node)
        name = node.name.to_s
        return false if wrapping_anchor_root?(node)

        Html::Navigator::HEADING_TAGS.include?(name) || name == 'a'
      end

      def wrapping_anchor_root?(node)
        return false unless node.name.to_s == 'a'

        tags = Html::Navigator::WRAPPING_ANCHOR_CHILD_TAGS
        node.find { |child| !child.equal?(node) && tags.include?(child.name.to_s) }
      end

      def shared_class_items_selector(roots)
        # Roots are never empty: capture needs MIN_SELECTOR_MATCHES matched segments first.
        shared = roots.map { |root| root.attrs.class_names }.reduce { |left, right| left & right }
        shared = shared.select { |name| css_identifier?(name) }
        return nil if shared.empty?

        "#{roots.first.name}.#{shared.min}"
      end

      def css_identifier?(name) = CSS_IDENTIFIER_START.match?(name) && !CSS_NON_IDENTIFIER_CHAR.match?(name)

      def unique_tag_items_selector(roots)
        names = roots.map { |root| root.name.to_s }.uniq
        names.join(', ') if names.size > 1
      end

      def path_items_selector(roots)
        css_from_trimmed_tag_path(common_path_prefix(roots.map(&:tag_path)))
      end

      def css_from_trimmed_tag_path(tag_path)
        segments = tag_path.split('/').reject(&:empty?)
        trimmed = trim_leading_items_segments(segments)
        trimmed.join(' > ')
      end

      def trim_leading_items_segments(segments)
        return segments if segments.empty?

        trimmed = segments.dup
        trimmed.shift while trimmed.any? && LEADING_TRIM_TAGS.include?(trimmed.first)
        trimmed.shift while trimmed.length > 1 && trimmed.first == 'div'
        trimmed.empty? ? [segments.last] : trimmed
      end

      def common_path_prefix(paths)
        segments = paths.map { |p| p.split('/').reject(&:empty?) }
        prefix = segments.first
        segments.each do |seg|
          i = 0
          i += 1 while i < prefix.length && i < seg.length && prefix[i] == seg[i]
          prefix = prefix[0...i]
        end
        "/#{prefix.join('/')}"
      end

      def build_channel(response, title = nil)
        {
          url: @url,
          title: title || channel_title_from(response),
          time_zone: CHANNEL_TIME_ZONE
        }.compact
      end

      def channel_title_from(response)
        Channel.from_response(response).title
      rescue Html2rss::Error
        nil
      end

      # Captured YAML carries only an items selector, so enhance is its one way to fill title and url.
      def enhance? = @options.enhance != false

      def suggested_channel_url(outcome)
        entry = outcome.scrape_target.entry_url.to_s
        effective = outcome.scrape_target.effective_url.to_s
        return effective unless Url.from_absolute(entry).same_document?(Url.from_absolute(effective))

        final = outcome.response.url.to_s
        return final unless Url.from_absolute(@url).same_document?(Url.from_absolute(final))

        nil
      rescue Html2rss::InvalidUrl
        nil
      end
    end
  end
end
