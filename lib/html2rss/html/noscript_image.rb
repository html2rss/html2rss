# frozen_string_literal: true

module Html2rss
  module Html
    ##
    # The real image a lazy-loading placeholder +img+ falls back to, after Mozilla Readability's
    # +_unwrapNoscriptImages+ (Apache-2.0). The one owner of the rule: the SST normalizer (cards) and the
    # description sanitizer both read it. Nothing is requested.
    module NoscriptImage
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
