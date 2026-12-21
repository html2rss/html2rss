# frozen_string_literal: true

module Html2rss
  class AutoSource
    module LinkDestination
      ##
      # The link labels of one page, read once: a label that links three or more different destinations is a
      # control of the page's cards ("read more", "open", a play button), whatever the language, and no
      # headline: a headline names one story. Two destinations do not make a label one, since a story can
      # run twice on a page.
      class RepeatedLabels
        # Fewest different destinations that make a label repeated.
        MIN_DESTINATIONS = 3

        ##
        # @param root [Html::SST::Node] the page tree
        # @param link_resolver [Scoring::LinkResolver] the page's resolver, which reads each link's destination
        def initialize(root, link_resolver)
          @link_resolver = link_resolver
          @links = root.find_all(&:link?).group_by { label(_1) }
          @repeated = {}
        end

        ##
        # @param text [String, nil] a link label
        # @return [Boolean] whether the page links {MIN_DESTINATIONS} or more destinations under it
        def repeated?(text)
          key = label(text)
          return false if key.empty?

          @repeated.fetch(key) { @repeated[key] = destinations(@links.fetch(key, [])) >= MIN_DESTINATIONS }
        end

        ##
        # @param group [Html::SST::Node] a part of the page
        # @param text [String] a link label
        # @return [Integer] how many links inside +group+ carry the label
        def count_in(group, text)
          key = label(text)
          group.find_all { _1.link? && label(_1) == key }.size
        end

        private

        def destinations(links) = links.filter_map { @link_resolver.destination_facts(_1)&.destination }.uniq.size

        def label(node_or_text)
          text = node_or_text.is_a?(Html::SST::Node) ? node_or_text.visible_text : node_or_text
          StringUtil.squish_unicode(text)
        end
      end
    end
  end
end
