# frozen_string_literal: true

module Html2rss
  class AutoSource
    ##
    # Builds an {Html2rss::Article} from an SST segment / ranked segment.
    # {Item} reads a card a selector config picked.
    # rubocop:disable-next Metrics/ClassLength -- SST field extractors colocated
    class ArticleExtractor
      # Raised when the extractor is built without the segment it extracts from.
      class InvalidError < Html2rss::ContractError; end

      # CSS class tokens that mark title-like nodes. Broad on purpose: also shared with
      # {Html2rss::Curation::Capture::SelectorCandidates}, which owns no copy of it.
      TITLE_CLASS_PATTERN = /title|font-bold|font-semibold/
      # Text that is only a clock time or a range of two (+11:00-12:00+): a time of day names no story.
      TIME_ONLY = /\A#{Article::Title::CLOCK}(?:[[:space:]]*[-–—][[:space:]]*#{Article::Title::CLOCK})?\z/
      # Elements that frame a page or a section of it: a group around a card never reaches one, since what a
      # landmark holds (a ticker, a masthead date) is no part of the card.
      LANDMARKS = Set[:main, :body, :html, :header, :footer, :nav, :aside].freeze
      private_constant :TIME_ONLY, :LANDMARKS

      class << self
        ##
        # @param ranked_or_segment [Scoring::RankedSegment, AutoSource::Segment]
        # @param base_url [String, Html2rss::Url]
        # @param scraper [Class, nil]
        # @param time_zone [String, nil] channel time zone for naive leftover dates; nil reads as UTC
        # @param link_resolver [Scoring::LinkResolver] the page's resolver, built for the same +base_url+;
        #   its already resolved URL of the primary link is reused instead of resolving it again, and it
        #   owns the page's +vocabulary+ (read for title type markers) and +text_classifier+ (the page-scoped
        #   label reader, so a label is normalized once)
        # @return [Html2rss::Article, nil] nil when the segment has no primary link (no URL of its own)
        def call(ranked_or_segment, base_url:, time_zone:, link_resolver:, scraper: nil)
          new(ranked_or_segment, base_url:, scraper:, time_zone:, link_resolver:).call
        end
      end

      # @param ranked_or_segment [Scoring::RankedSegment, AutoSource::Segment]
      # @param base_url [String, Html2rss::Url]
      # @param scraper [Class, nil]
      # @param time_zone [String, nil] channel time zone for naive leftover dates; nil reads as UTC
      # @param link_resolver [Scoring::LinkResolver] see {.call}
      def initialize(ranked_or_segment, base_url:, scraper:, time_zone:, link_resolver:)
        segment = ranked_or_segment.is_a?(Scoring::RankedSegment) ? ranked_or_segment.segment : ranked_or_segment
        raise InvalidError, 'segment is required' unless segment.is_a?(AutoSource::Segment)

        @root = segment.root_node
        @selected_anchor = segment.primary_link
        @base_url = base_url
        @scraper = scraper
        @time_zone = time_zone
        @link_resolver = link_resolver
        @vocabulary = link_resolver.vocabulary
        @classifier = link_resolver.text_classifier
      end

      ##
      # @return [Html2rss::Article, nil]
      def call
        return unless @selected_anchor

        article = Article.new(**fields, scraper: @scraper)
        article.valid? ? article : nil
      end

      ##
      # The card's article attributes, before {Article} validation.
      #
      # @return [Hash{Symbol => Object}]
      def fields # rubocop:disable Metrics/MethodLength
        title = title_from_in_card_sources
        lines = leftover_lines_from(@root)
        published_at = extract_published_at(lines) || title_chip_date
        root, lines, published_at = parent_card_fields(title, lines, published_at)
        {
          title: Article::Title.compose(title, kicker: title_pieces.kicker_text, vocabulary: @vocabulary),
          url: extract_url,
          image: extract_image,
          description: description_from(lines, title),
          id: parse_id_from_dom,
          published_at:, author: ArticleRules::Byline.first_author(lines),
          enclosures: extract_enclosures,
          categories: extract_categories(title, root:)
        }
      end

      private

      # Leftover text minus the lines a date already used; bylines are dropped by the description rule itself.
      def description_from(lines, title)
        ArticleRules::Description.from_lines(ArticleRules::Date.without_dates(lines),
                                             vocabulary: @vocabulary, title:, classifier: @classifier)
      end

      def extract_url
        @extract_url ||= @link_resolver.destination_facts(@selected_anchor)&.url
      end

      # Kicker and headline text ({TitlePieces}) of this card.
      def title_pieces
        @title_pieces ||= TitlePieces.new(@root, heading || @selected_anchor, anchor: @selected_anchor,
                                                                              vocabulary: @vocabulary)
      end

      # Prefer a non-junk headline ({Article} composes it with {#kicker_text}). A credit-only card
      # blanks to nil, and Cleanup drops the untitled item as +blank_title+. Other junk shapes stay
      # present so Cleanup rejects them under their own reason (slug, CMS, template). A link label the page
      # repeats over several destinations is no headline when a better title exists, but it never changes
      # which cards are admitted: another link to the card's URL, or the heading of its own group (for a label
      # that would have admitted the card), comes first, and the label itself is the title when nothing else is.
      #
      # @return [String, nil]
      def title_from_in_card_sources
        return @title_from_in_card_sources if defined?(@title_from_in_card_sources)

        @title_from_in_card_sources = pick_title
      end

      def pick_title
        kept, repeated = title_candidates(heading, @selected_anchor)
        clean = first_clean(kept)
        return clean if clean

        more, more_repeated = title_candidates(*other_card_links)
        kept += more
        repeated += more_repeated
        first_clean(kept) || group_headline(repeated.first) || first_clean(repeated) ||
          (kept + repeated).find { |text| junk_reason(text) != :credit }
      end

      def first_clean(candidates) = candidates.find { |text| junk_reason(text).nil? }

      def junk_reason(text) = AutoSource::Cleanup.junk_reason(text, vocabulary: @vocabulary, classifier: @classifier)

      # The headline text of each source, in order, without a time of day (a podcast slot, a clock): a link around
      # a heading that is only a time is no headline either. A link label the page repeats over several
      # destinations ({LinkDestination::RepeatedLabels}) is set apart.
      #
      # @param sources [Array<Html::SST::Node, nil>] heading and link nodes
      # @return [Array(Array<String>, Array<String>)] the headline texts, and the repeated labels
      def title_candidates(*sources)
        texts = sources.compact.map { [_1, headline_of(_1)] }.select(&:last).uniq(&:last)
        repeated, kept = texts.partition { |node, text| repeated_label?(node, text) }
        [kept.map(&:last), repeated.map(&:last)]
      end

      # @return [String, nil] the headline text of +node+, nil when it is empty or only a time
      def headline_of(node)
        text = title_pieces.headline_text(node).to_s.strip
        text unless text.empty? || text.match?(TIME_ONLY) || time_heading_inside?(node)
      end

      def time_heading_inside?(node)
        node.link? && heading && Html::SST::Index.descendant_or_self?(heading, node) &&
          title_pieces.headline_text(heading).to_s.strip.match?(TIME_ONLY)
      end

      def repeated_labels = @link_resolver.repeated_labels(Html::SST::Index.for_node!(@root).root)

      def repeated_label?(node, text) = node.link? && repeated_labels.repeated?(text)

      # The other links of the card to its destination.
      def other_card_links
        destination = card_destination
        @root.find_all { |n| n.link? && !n.equal?(@selected_anchor) && card_destination(n) == destination }
      end

      def card_destination(link = @selected_anchor)
        (@destinations ||= {}.compare_by_identity).fetch(link) do
          @destinations[link] = @link_resolver.destination_facts(link)&.destination
        end
      end

      # The headline of the nearest group around the card that holds a heading, among the groups that hold +label+
      # (the repeated label of the card's link) once: the story the label belongs to, never a neighbour's. A group
      # of several headings has none. Only a label that would admit the card on its own is replaced, so the heading
      # never admits a card the label does not.
      #
      # @param label [String, nil]
      # @return [String, nil]
      def group_headline(label)
        return unless label && admits?(label)

        group, headings = labelled_groups(label).lazy.map { [_1, _1.find_all(&:heading?)] }
                                                .find { |_, found| found.any? }
        headline_in(group, headings.first) if headings&.one?
      end

      def headline_in(group, heading)
        pieces = TitlePieces.new(group, heading, anchor: @selected_anchor, vocabulary: @vocabulary)
        pieces.headline_text(heading).to_s.strip.then { _1 unless _1.empty? }
      end

      def admits?(title)
        AutoSource::Cleanup.title_reject_reason(title, vocabulary: @vocabulary, classifier: @classifier).nil?
      end

      # The card, then the ancestors that hold +label+ once.
      def labelled_groups(label)
        index = Html::SST::Index.for_node!(@root)
        [@root, *index.each_ancestor(@root).take_while { labelled_once?(_1, label) }]
      end

      def labelled_once?(node, label)
        usable = Html::Navigator.usable_card_parent?(node, vocabulary: @vocabulary)
        usable && repeated_labels.count_in(node, label) == 1
      end

      def heading
        @heading ||= Html::Navigator.best_heading(card_headings)
      end

      # The headings of the card. A root that holds several cards (a module: its label is a heading above the cards,
      # often a higher level than their headlines) leaves out the headings outside the card's own group (see
      # {#own_group}) when the card has one inside it; a card with no heading of its own keeps the module's.
      def card_headings
        all = @root.find_all(&:heading?)
        own = all.select { Html::SST::Index.descendant_or_self?(_1, own_group) }
        own.empty? || own.size == all.size || !other_cards?(all) ? all : own
      end

      # The widest group around the card's link, inside the root, that links no other destination: the card with its
      # own sub-headlines, image and metadata, and none of its neighbours.
      def own_group
        @own_group ||= begin
          chain = [@selected_anchor, *Html::SST::Index.for_node!(@root).each_ancestor(@selected_anchor)]
          chain.take_while { Html::SST::Index.descendant_or_self?(_1, @root) && one_card?(_1, card_destination) }
               .last || @selected_anchor
        end
      end

      # Whether the root holds a heading tied to a link to another destination.
      def other_cards?(headings)
        @root.find_all(&:link?).any? do |link|
          other = card_destination(link)
          other && other != card_destination && headings.any? { tied?(_1, link) }
        end
      end

      def tied?(node, link)
        Html::SST::Index.descendant_or_self?(node, link) || Html::SST::Index.descendant_or_self?(link, node)
      end

      def leftover_lines_from(node)
        times = node.find_all { |n| n.name == :time }
        exclude = [heading, @selected_anchor, title_pieces.kicker, *times, *title_pieces.concealed_within(node)].compact
        lines = ArticleRules::Description.lines_from(node.visible_text(exclude:))
        lines + anchor_paragraphs(node, exclude - [@selected_anchor])
      end

      # An anchor inside the card stays out of the leftover text, and a lead paragraph can sit within it next to
      # the title; those paragraphs are read on their own. A paragraph the headline is built from (the title
      # reads the whole anchor when no piece is marked as the headline) is title, not description. An anchor
      # that is the card itself is read whole.
      def anchor_paragraphs(node, exclude)
        return [] if @selected_anchor.nil? || node.equal?(@selected_anchor)

        headline = title_from_in_card_sources.to_s
        concealed = title_pieces.concealed_within(@selected_anchor)
        lines = seen_paragraphs(concealed).flat_map { |p| ArticleRules::Description.lines_from(p.visible_text(exclude: exclude + concealed)) }
        lines.reject { |line| headline.include?(line) }
      end

      # Paragraphs of the selected anchor outside every concealed element.
      def seen_paragraphs(concealed)
        @selected_anchor.find_all do |n|
          n.name == :p && concealed.none? { Html::SST::Index.descendant_or_self?(n, _1) }
        end
      end

      def heading_or_anchor_miss?(title, lines, published_at)
        Html::CardWalk.miss?(
          heading_or_anchor_item: @root.heading? || @root.name == :a,
          published_at:,
          description: ArticleRules::Description.from_lines(lines,
                                                            vocabulary: @vocabulary, title:, classifier: @classifier)
        )
      end

      # The card's root, leftover lines and date: read from the parent card when the card is cut at its headline,
      # else from the card around it that holds nothing but this card and one date.
      def parent_card_fields(title, lines, published_at)
        root, lines, published_at = walk_to_parent_card(title, lines, published_at)
        [root, lines, published_at || group_published_at]
      end

      def walk_to_parent_card(title, lines, published_at)
        return @root, lines, published_at unless heading_or_anchor_miss?(title, lines, published_at)

        parent = immediate_card_parent
        if !parent || crowded_parent?(parent)
          Log.debug { "parent-walk abort at #{sst_parent&.name}" }
          return @root, lines, published_at
        end

        new_lines = leftover_lines_from(parent)
        new_date = extract_published_at(new_lines, root: parent)
        [parent, new_lines, new_date || published_at]
      end

      def immediate_card_parent
        parent = sst_parent
        Html::SST::Index.for_node!(@root).parent_until(parent, ->(node) { usable_walk_parent?(node) })
      end

      def usable_walk_parent?(node)
        Html::Navigator.usable_card_parent?(node, vocabulary: @vocabulary) && !thin_heading_wrapper?(node)
      end

      def thin_heading_wrapper?(node)
        Html::CardWalk.thin_wrapper?(
          children: node.children,
          item: @root,
          descendant_of: ->(item, child) { Html::SST::Index.descendant_or_self?(item, child) }
        )
      end

      def crowded_parent?(node)
        Html::CardWalk.crowded?(
          heading_count: node.each_node.count(&:heading?),
          distinct_main_hrefs: distinct_main_hrefs(node)
        )
      end

      def distinct_main_hrefs(node)
        node.each_node.filter_map { |candidate| candidate.attrs.href if candidate.link? }.uniq.size
      end

      def sst_parent
        Html::SST::Index.for_node!(@root).parent_of(@root)
      end

      # DOM id of the card (the root or its first descendant carrying one), else the link's path. The path is never
      # empty: a web URL has at least +/+, and an opaque URL (+mailto:+, +tel:+, +javascript:+) yields no article.
      # A hierarchical non-web URL (+ftp://x.com/a+) keeps its path; Cleanup drops it later.
      def parse_id_from_dom
        @root.find { |n| n.attrs.id }&.attrs&.id || extract_url&.path
      end

      def extract_image = Url.resolve_web(ArticleRules::Image.from_card(@root), @base_url)

      def extract_published_at(lines, root: @root)
        nodes = root.each_node.to_a
        datetimes = ArticleRules::Date.datetimes(nodes)
        data = nodes.flat_map { |n| ArticleRules::Date.data_values(n.attrs.raw) }
        ArticleRules::Date.earliest(datetimes, leftover_lines: lines, time_zone: @time_zone, data_strings: data) ||
          ArticleRules::Date.earliest(datetimes,
                                      leftover_lines: lines.filter_map { ArticleRules::Byline.date_head(_1) },
                                      time_zone: @time_zone, data_strings: data)
      end

      # The date of a chip the headline title left out, or of a date element inside the kicker, when nothing else in
      # the card dates it.
      def title_chip_date
        texts = [heading, @selected_anchor].flat_map { |n| title_pieces.dropped_texts(n) } + title_pieces.kicker_dates
        ArticleRules::Date.earliest([], leftover_lines: texts, time_zone: @time_zone)
      end

      # The date beside a card cut at its headline: the nearest group around the card that holds a date, when the
      # group links only the card's own destination (it holds no neighbour) and holds exactly one date. A landmark
      # element, a group with a link elsewhere and a group with two dates end the search, so a neighbour's or the
      # page's date is never taken.
      def group_published_at
        destination = card_destination
        return unless destination

        groups = Html::SST::Index.for_node!(@root).each_ancestor(@root).lazy.take_while { one_card?(_1, destination) }
        dates = groups.map { group_dates(_1) }.find(&:any?)
        dates.first if dates&.one?
      end

      def one_card?(group, destination)
        !LANDMARKS.include?(group.name) &&
          group.each_node.all? { |node| !node.link? || [nil, destination].include?(card_destination(node)) }
      end

      # @return [Array<DateTime>] the distinct instants of the +datetime+ values inside +group+
      def group_dates(group)
        values = ArticleRules::Date.datetimes(group.each_node.to_a)
        values.filter_map { ArticleRules::Date.earliest([_1], time_zone: @time_zone) }.uniq
      end

      def extract_enclosures = ArticleRules::Enclosure.unique(collect_enclosures(@root, nil, []))

      # Depth-first in document order, carrying the nearest player ancestor's name for +source+ elements.
      def collect_enclosures(node, player, found)
        name = node.name.name
        attrs = node.attrs
        enclosure = ArticleRules::Enclosure.from_element(name, @base_url, src: attrs.src, href: attrs.href,
                                                                          type: attrs.type) { player }
        found << enclosure if enclosure
        player = name if ArticleRules::Enclosure::MEDIA_ELEMENTS.include?(name)
        node.children.each { |child| collect_enclosures(child, player, found) }
        found
      end

      def extract_categories(title, root: @root)
        ArticleRules::Category::Collector.new(vocabulary: @vocabulary, title:, classifier: @classifier)
                                         .collect_from(root)
      end
    end
  end
end
