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

        private

        attr_reader :time_zone

        ##
        # A card whose root sits in a nav, menu or navigation/menu/dialog role is site navigation, not a listing
        # item: its anchors all sit in that landmark. When every admitted card is such a card, the page's listing
        # itself lives in the landmark (an archive or release list inside a +nav+), so all of them stay.
        #
        # @param ranked [Array<#root_node>] the cards the scraper admitted
        # @return [Array<#root_node>]
        def without_navigation_cards(ranked)
          content = ranked.reject { in_navigation?(_1.root_node) }
          content.empty? ? ranked : content
        end

        def in_navigation?(node)
          [node, *document.index.each_ancestor(node)].any? do |curr|
            Html2rss::Html::SST::Tags.navigation_landmark?(curr.name.name, curr.attrs.raw['role'])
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
