# frozen_string_literal: true

module Html2rss
  module FeedBuilder
    class Rss
      ##
      # Represents a stylesheet.
      class Stylesheet
        class << self
          ##
          # Adds the stylesheet XML tags to the RSS. `text/xsl` entries are deprecated (browsers removed XSLT):
          # they are dropped and each logs one deprecation warning.
          #
          # @param maker [RSS::Maker::RSS20] RSS maker object.
          # @param stylesheets [Array<Html2rss::FeedBuilder::Rss::Stylesheet>] Array of stylesheet configurations.
          # @return [nil]
          def add(maker, stylesheets)
            stylesheets.each do |stylesheet|
              next if drop_deprecated?(stylesheet)

              add_stylesheet(maker, stylesheet)
            end
          end

          private

          def drop_deprecated?(stylesheet)
            return false unless stylesheet.type == XSL_TYPE

            Log.event(:warn, 'stylesheet.deprecated', href: stylesheet.href, type: XSL_TYPE,
                                                      reason: 'browsers removed XSLT; entry dropped')
            true
          end

          ##
          # Adds a single Stylesheet to the RSS.
          #
          # @param maker [RSS::Maker::RSS20] RSS maker object.
          # @param stylesheet [Html2rss::FeedBuilder::Rss::Stylesheet] Stylesheet configuration.
          # @return [nil]
          def add_stylesheet(maker, stylesheet)
            maker.xml_stylesheets.new_xml_stylesheet do |xss|
              xss.href = Rss.xml_text(stylesheet.href)
              xss.type = stylesheet.type
              xss.media = Rss.xml_text(stylesheet.media)
            end
          end
        end

        # Deprecated MIME type: still accepted by validation, dropped from the output.
        XSL_TYPE = 'text/xsl'

        # Allowed stylesheet MIME types for RSS processing instructions.
        TYPES = ['text/css', XSL_TYPE].to_set.freeze

        # @param href [String] stylesheet URL
        # @param type [String] MIME type (`text/css` or `text/xsl`)
        # @param media [String] media query hint for the stylesheet
        def initialize(href:, type:, media: 'all')
          raise InvalidOption, 'stylesheet.href must be a String' unless href.is_a?(String)
          raise InvalidOption, 'stylesheet.type invalid' unless TYPES.include?(type)
          raise InvalidOption, 'stylesheet.media must be a String' unless media.is_a?(String)

          @href = href
          @type = type
          @media = media
        end
        attr_reader :href, :type, :media
      end
    end
  end
end
