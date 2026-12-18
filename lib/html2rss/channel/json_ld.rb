# frozen_string_literal: true

require 'json'

module Html2rss
  class Channel
    ##
    # The page-level facts of a page's JSON-LD: only top-level nodes and +@graph+ members count, so a listing's
    # nested article never speaks for the channel. Sloppy scripts are repaired
    # ({Html::JsonLdParser}); unrepairable ones are skipped.
    class JsonLd
      # @param document [Nokogiri::HTML5::Document]
      def initialize(document)
        @nodes = Html::Probe.scripts(document, Html::Probe::APPLICATION_LD_JSON).flat_map { |script| nodes_of(script) }
      end

      # @return [String, nil] the first non-blank +description+
      def description = first('description')

      # @return [String, nil] the first non-blank +inLanguage+
      def in_language = first('inLanguage')

      # @return [String, nil] the first +publisher+ name (a string, an object's +name+, or the first of a list)
      def publisher_name = first('publisher', %w[name])

      # @return [String, nil] the first +image+ reference (a string, an ImageObject +url+ or +contentUrl+, or the
      #   first of a list)
      def image = first('image', %w[url contentUrl])

      private

      def first(key, object_keys = []) = @nodes.filter_map { |node| text_of(node[key], object_keys) }.first

      def text_of(value, object_keys)
        case value
        when String then StringUtil.stripped(value)
        when Hash then object_keys.filter_map { |key| text_of(value[key], []) }.first
        when Array then value.lazy.filter_map { |item| text_of(item, object_keys) }.first
        end
      end

      def nodes_of(script)
        parsed = Html::JsonLdParser.parse(script.text)
        (parsed.is_a?(Array) ? parsed : [parsed]).grep(Hash).flat_map do |node|
          graph = node['@graph']
          [node, *(graph.is_a?(Array) ? graph.grep(Hash) : [])]
        end
      rescue JSON::ParserError
        []
      end
    end
  end
end
