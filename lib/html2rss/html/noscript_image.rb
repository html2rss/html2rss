# frozen_string_literal: true

module Html2rss
  module Html
    ##
    # The real image a lazy-loading placeholder +img+ falls back to, after Mozilla Readability's
    # +_unwrapNoscriptImages+ (Apache-2.0). The one owner of the rule: the SST normalizer (cards) and the
    # description sanitizer both read it. Nothing is requested.
    module NoscriptImage
      # Source attributes of the twin; the placeholder's own stay when the twin lacks one.
      SOURCE_ATTRIBUTES = %w[src srcset].freeze
      # Size attributes of the twin; the placeholder's never stay.
      SIZE_ATTRIBUTES = %w[width height].freeze
      # Every attribute {carried} reads.
      ATTRIBUTES = [*SOURCE_ATTRIBUTES, *SIZE_ATTRIBUTES].freeze

      class << self
        ##
        # @param img [Nokogiri::XML::Node, nil] a placeholder +img+
        # @return [Nokogiri::XML::Node, nil] the +img+ inside the +noscript+ that directly follows the placeholder
        #   (or the single-image wrapper around it) and holds nothing but that image
        def of(img)
          return unless img&.name == 'img'

          top = img
          top = top.parent while sole_wrapped?(top)
          noscript = top.next_element
          single_image(noscript) if noscript&.name == 'noscript'
        end

        # The image attributes a placeholder shows once its noscript twin is applied, the one owner of that
        # swap for cards and descriptions: the twin's +src+ and +srcset+, each falling back to the placeholder's
        # own when the twin lacks it, and the twin's +width+ and +height+ only. A placeholder's size (often 1x1)
        # describes the placeholder, so it never carries over.
        #
        # @param img [Nokogiri::XML::Node] the placeholder
        # @param twin [Nokogiri::XML::Node, nil] its {of} twin
        # @return [Hash{String => String}, nil] +nil+ when the twin gives neither +src+ nor +srcset+
        def carried(img, twin)
          return unless twin && (twin['src'] || twin['srcset'])

          SOURCE_ATTRIBUTES.to_h { [_1, twin[_1] || img[_1]] }.merge(SIZE_ATTRIBUTES.to_h { [_1, twin[_1]] }).compact
        end

        # The sole image inside +element+ when it holds nothing else: elements with one element child and
        # no text, down to an +img+ (Readability's +_isSingleImage+).
        #
        # @param element [Nokogiri::XML::Node]
        # @return [Nokogiri::XML::Node, nil]
        def single_image(element)
          node = element
          node = node.element_children.first while single_element_child?(node)
          node if node.name == 'img'
        end

        # Whether +node+ is the only element in a text-free parent. Sibling checks come first and are O(1), so
        # a parent of many images never counts its children per image.
        #
        # @param node [Nokogiri::XML::Node]
        # @return [Boolean]
        def sole_wrapped?(node)
          parent = node.parent
          parent.is_a?(Nokogiri::XML::Element) && parent.name != 'body' && node.previous_element.nil? &&
            node.next_element.nil? && parent.text.strip.empty?
        end

        private

        def single_element_child?(element) = element.element_children.size == 1 && element.text.strip.empty?
      end
    end
  end
end
