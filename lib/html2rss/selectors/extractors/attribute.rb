# frozen_string_literal: true

module Html2rss
  class Selectors
    module Extractors
      ##
      # Returns the value of the attribute.
      #
      # Imagine this +time+ HTML tag with a +datetime+ attribute:
      #
      #     <time datetime="2019-07-01">...</time>
      #
      # YAML usage example:
      #
      #    selectors:
      #      link:
      #        selector: time
      #        extractor: attribute
      #        attribute: datetime
      #
      # Would return:
      #    '2019-07-01'
      #
      # In case you're extracting a date or a time, consider parsing it
      # during post processing with {PostProcessors::ParseTime}.
      #
      # The +datetime+ attribute of a +time+, +ins+ or +del+ is read as the HTML Standard defines it
      # ({Html2rss::Html::DatetimeValue}): a valid date
      # or date-time is returned as written, anything else (+datetime="garbage"+, +"July 1 2019"+, a bare time,
      # an epoch) is no date, and the element's visible text is returned instead.
      class Attribute
        # Config-facing options contract (validator introspection; +selector+ is runtime-only).
        OPTIONS = [
          OptionSpec.new(name: :attribute, type: String)
        ].freeze

        # JSON Schema description, exported by {SchemaExport}.
        DESCRIPTION = 'Return the value of an HTML attribute on the selected element. ' \
                      'Requires sibling selector option `attribute` (attribute name).'

        # Example extractor name values for JSON Schema +examples+.
        EXAMPLES = [
          'attribute'
        ].freeze

        ##
        # Initializes the Attribute extractor.
        #
        # @param xml [Nokogiri::XML::Element]
        # @param attribute [String, nil] attribute name to extract from the selected element
        # @param selector [String, nil] CSS selector used to find the element
        def initialize(xml, attribute: nil, selector: nil, **)
          @attribute = attribute
          @element = Extractors.first_element(xml, selector)
        end

        ##
        # Retrieves and returns the attribute's value as a string.
        #
        # @return [String] The value of the attribute.
        def call
          value = @element&.[](@attribute).to_s
          return value unless @attribute == 'datetime' && datetime_element?

          Html2rss::Html::DatetimeValue.reading(value, StringUtil.squish(@element.text)).to_s
        end

        private

        # A +time+, +ins+ or +del+ carrying the attribute; +datetime+ on any other element is no date.
        def datetime_element?
          @element.is_a?(Nokogiri::XML::Element) && @element.key?('datetime') && Html2rss::Html::DatetimeValue.applies_to?(@element)
        end
      end
    end
  end
end
