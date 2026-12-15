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
          # they are dropped and each (href, type) logs one deprecation warning per process.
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

          # Forgets which deprecated entries were already warned about. Only for specs.
          #
          # @api private
          # @return [void]
          def reset_warned!
            WARNED_MUTEX.synchronize { WARNED.clear }
          end

          private

          def drop_deprecated?(stylesheet)
            return false unless stylesheet.type == XSL_TYPE

            warn_once(stylesheet)
            true
          end

          def warn_once(stylesheet)
            return unless WARNED_MUTEX.synchronize { WARNED.add?([stylesheet.href, stylesheet.type]) }

            Log.event(:warn, 'stylesheet.deprecated', href: stylesheet.href, type: XSL_TYPE,
                                                      reason: 'browsers removed XSLT; entry dropped')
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

        # (href, type) pairs already warned about; keeps a long-running server from logging on every render.
        WARNED = Set.new
        WARNED_MUTEX = Mutex.new
        private_constant :WARNED, :WARNED_MUTEX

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
