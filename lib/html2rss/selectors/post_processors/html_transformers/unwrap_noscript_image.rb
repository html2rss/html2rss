# frozen_string_literal: true

module Html2rss
  class Selectors
    module PostProcessors
      module HtmlTransformers
        ##
        # Transformer that gives a lazy-loading placeholder +img+ the real image of the +noscript+ that follows it
        # ({AutoSource::ArticleRules::Image.noscript_image}, after Mozilla Readability's +_unwrapNoscriptImages+,
        # Apache-2.0) and drops every +noscript+, so the image shows once. A +noscript+ is never description
        # content; its fallback markup would otherwise duplicate the image it stands in for.
        class UnwrapNoscriptImage
          # Attributes of the placeholder that name its image or size; the noscript image's replace them.
          PLACEHOLDER_ATTRIBUTES = [*AutoSource::ArticleRules::Image::LAZY_SRC_ATTRIBUTES,
                                    AutoSource::ArticleRules::Image::LAZY_SRCSET_ATTRIBUTE,
                                    'src', 'srcset', 'width', 'height'].freeze
          # Attributes carried from the noscript image.
          CARRIED_ATTRIBUTES = %w[src srcset width height].freeze

          # @param node_name [String] node name currently being transformed
          # @param node [Nokogiri::XML::Node] node currently being transformed
          # @param _env [Hash] transformer context
          # @option _env [Object] :_reserved reserved for transformer pipeline context
          # @return [void]
          def call(node_name:, node:, **_env)
            case node_name
            when 'img' then swap(node, AutoSource::ArticleRules::Image.noscript_image(node))
            when 'noscript' then drop(node)
            end
          end

          private

          # Children first: Sanitize walks into an unlinked node, and an +img+ there is wrapped and re-walked
          # without end.
          def drop(noscript)
            noscript.children.unlink
            noscript.unlink
          end

          def swap(placeholder, twin)
            return unless twin

            PLACEHOLDER_ATTRIBUTES.each { placeholder.remove_attribute(_1) }
            CARRIED_ATTRIBUTES.each { |name| placeholder[name] = twin[name] if twin[name] }
          end
        end
      end
    end
  end
end
