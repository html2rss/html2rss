# frozen_string_literal: true

module Html2rss
  class AutoSource
    module Scraper
      ##
      # Shared plumbing of the heuristic page-card scrapers ({Html}, {SemanticHtml}): one memoized
      # SST document and link resolver per page, provided by AutoSource or built on demand.
      # Subclasses own segmenting, ranking, +each+ and +extractable?+.
      class PageCards < Base
        # Absolute base URL used when probe-time detection needs to normalize relative hrefs.
        DETECTION_BASE_URL = 'https://example.com'

        # @param parsed_body [Nokogiri::HTML5::Document, nil] parsed HTML document
        # @return [Boolean] true when a probe instance finds ranked segments
        def self.articles?(parsed_body)
          return false unless parsed_body

          new(parsed_body, url: DETECTION_BASE_URL).extractable?
        end

        # @param parsed_body [Nokogiri::HTML5::Document, nil] parsed HTML document
        # @param url [String, Html2rss::Url] page URL used to resolve relative links
        # @param document [Html2rss::Html::SST::Document, nil] shared document built once per page
        # @param link_resolver [Scoring::LinkResolver, nil] shared link resolver
        # @param time_zone [String, nil] channel time zone for naive leftover dates
        def initialize(parsed_body = nil, url:, document: nil, link_resolver: nil, time_zone: nil)
          super(parsed_body, url:)
          @time_zone = time_zone
          @provided_document = document
          @provided_link_resolver = link_resolver
        end

        # Score features that show a card is an article, not a bare link.
        ARTICLE_TRAITS = %i[publish_marker descriptive_context article_container content_tokens content_path].freeze
        # Fewest cards the navigation rule may leave; below it the cards stay.
        MIN_CARDS_AFTER_NAVIGATION = 2
        private_constant :ARTICLE_TRAITS, :MIN_CARDS_AFTER_NAVIGATION

        private

        attr_reader :time_zone

        ##
        # An undated card whose root sits in a nav or menu is site navigation, not a listing item. A card that
        # shows a publish marker stays (a dated archive in a +nav+), and so do all of them when navigation cards
        # are more than half of the admitted cards: then the listing itself lives there. Bare links (no article
        # trait and a path that does not end like a post) in a nav go even then, unless that would leave fewer than
        # {MIN_CARDS_AFTER_NAVIGATION} cards: then the cards stay as the plain rule leaves them.
        #
        # @param ranked [Array<Scoring::RankedSegment>] the cards the scraper admitted
        # @return [Array<Scoring::RankedSegment>]
        def without_navigation_cards(ranked)
          navigation = ranked.select { in_navigation?(_1.root_node) }
          majority = navigation.size * 2 > ranked.size
          dropped = majority ? navigation.select { bare_link?(_1) } : navigation
          kept = ranked - undated(dropped)
          return kept if kept.size >= MIN_CARDS_AFTER_NAVIGATION

          majority ? ranked : kept
        end

        def undated(cards) = cards.reject { _1.score.breakdown.key?(:publish_marker) }

        def bare_link?(entry)
          !entry.score.breakdown.keys.intersect?(ARTICLE_TRAITS) && !facts_of(entry)&.strong_post_suffix
        end

        def facts_of(entry) = entry.primary_link && link_resolver.destination_facts(entry.primary_link)

        def in_navigation?(node)
          [node, *document.index.each_ancestor(node)].any? do |curr|
            Html2rss::Html::SST::Tags.navigation_landmark?(curr.name.name)
          end
        end

        def link_resolver
          @link_resolver ||= @provided_link_resolver || Scoring::LinkResolver.new(url)
        end

        def document
          @document ||= @provided_document || Html2rss::Html::SST::Normalizer.call(parsed_body,
                                                                                   vocabulary: link_resolver.vocabulary)
        end
      end
    end
  end
end
