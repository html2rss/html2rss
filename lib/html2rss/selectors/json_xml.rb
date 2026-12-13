# frozen_string_literal: true

require 'cgi/escape'

module Html2rss
  class Selectors
    ##
    # Internal data converter helper: converts a Ruby object (e.g. parsed JSON response)
    # to an XML format string that Nokogiri parses as XML, so keys named like HTML raw-text elements
    # (+title+, +script+, +textarea+, ...) stay selectable. Tag names are downcased, as under the former HTML5
    # parse, so selectors use lowercase key names. A key that is not a valid XML name (+@id+, +0+) is emitted
    # as the generic +<object>+ wrapper, so its children stay reachable and the document stays parseable.
    module JsonXml
      # Wrapper tags used for top-level collection conversion.
      OBJECT_TO_XML_TAGS = {
        hash: ['<object>', '</object>'],
        array: ['<array>', '</array>']
      }.freeze

      # A downcased key that XML accepts as an element name (ASCII only; anything else becomes +<object>+).
      XML_NAME = /\A[a-z_][a-z0-9_.-]*\z/

      class << self
        ##
        # Converts the object to XML format.
        #
        # @param object [Object] any Ruby object (Hash, Array, String, Symbol, etc.)
        # @return [String] representing the object in XML
        def call(object)
          object_to_xml(object).tap do |converted|
            Html2rss::Log.debug("#{self}: converted object to XML (#{converted.bytesize} bytes)")
          end
        end

        private

        def object_to_xml(object)
          case object
          when Hash
            hash_to_xml(object)
          when Array
            array_to_xml(object)
          else
            CGI.escapeHTML(object.to_s)
          end
        end

        def hash_to_xml(object)
          prefix, suffix = OBJECT_TO_XML_TAGS[:hash]
          inner_xml = object.each_with_object(+'') do |(key, value), str|
            tag = tag_name(key)
            str << "<#{tag}>#{object_to_xml(value)}</#{tag}>"
          end

          "#{prefix}#{inner_xml}#{suffix}"
        end

        def tag_name(key)
          name = key.to_s.downcase
          name.match?(XML_NAME) ? name : 'object'
        end

        def array_to_xml(object)
          prefix, suffix = OBJECT_TO_XML_TAGS[:array]
          inner_xml = object.each_with_object(+'') { |value, str| str << object_to_xml(value) }

          "#{prefix}#{inner_xml}#{suffix}"
        end
      end
    end
  end
end
