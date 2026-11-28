# frozen_string_literal: true

module Html2rss
  class AutoSource
    module ArticleRules
      module Category
        ##
        # Accumulates unique category values for one article, keeping insertion order.
        class Collector
          # Nested blocks that mean a category node is actually a content container.
          CONTAINER_NAMES = Set[:p, :article, :section].freeze

          ##
          # @param vocabulary [Vocabulary::Scope] the page language's scope
          # @param title [String, nil] article title used to reject title-echo values
          # @param classifier [LinkDestination::TextClassifier] the page's label reader
          def initialize(vocabulary:, title: nil, classifier: LinkDestination::TextClassifier.for(vocabulary))
            @vocabulary = vocabulary
            @classifier = classifier
            @title = title
            @values = Set.new
          end

          ##
          # Adds one stripped category value unless it is blank or rejected as chrome.
          #
          # @param text [String, nil]
          # @return [void]
          def add(text)
            value = text.to_s.strip
            return if value.empty?
            return if Category.junk?(value, title: @title)
            return unless Description.keep?(value, vocabulary: @vocabulary, title: @title, type_chips: false,
                                                   classifier: @classifier)

            @values.add(value)
          end

          ##
          # Adds each non-blank line of newline-delimited text as a separate category value.
          #
          # @param text [String, nil]
          # @return [void]
          def add_split(text)
            return unless text

            text.split(/\n+/).each { |line| add(line) }
          end

          ##
          # Collects the values of every category-marked node under +root+: the text of class-marked nodes
          # (links first, else the visible text) and the value of each category-named attribute.
          #
          # @param root [Html::SST::Node] the card
          # @return [Array<String>] collected values in insertion order
          def collect_from(root)
            root.find_all { |n| candidate?(n) }.each do |element|
              add_text(element) if !element.equal?(root) && Category.class_match?(element.attrs.class_names)
              element.attrs.raw.each { |name, value| add(value) if Category.attr_name_match?(name) }
            end
            to_a
          end

          ##
          # @return [Array<String>] collected values in insertion order
          def to_a
            @values.to_a
          end

          private

          def candidate?(node)
            Category.class_match?(node.attrs.class_names) || node.attrs.raw.any? { |k, _| Category.attr_name_match?(k) }
          end

          def add_text(element)
            return if container?(element)
            return add(element.visible_text) if element.link?

            anchors = element.find_all(&:link?)
            anchors.any? ? anchors.each { |a| add(a.visible_text) } : add_split(element.visible_text)
          end

          def container?(element)
            element.find { |node| !node.equal?(element) && (node.heading? || CONTAINER_NAMES.include?(node.name)) }
          end
        end
      end
    end
  end
end
