# frozen_string_literal: true

module Html2rss
  class Selectors
    module PostProcessors
      module HtmlTransformers
        ##
        # Transformer that gives a lazy-loading placeholder +img+ the real image of the +noscript+ that follows it
        # ({Html::NoscriptImage.of}, after Mozilla Readability's +_unwrapNoscriptImages+,
        # Apache-2.0) and drops every +noscript+, so the image shows once. A +noscript+ is never description
        # content; its fallback markup would otherwise duplicate the image it stands in for.
        class UnwrapNoscriptImage
          # @param node_name [String] node name currently being transformed
          # @param node [Nokogiri::XML::Node] node currently being transformed
          # @param _env [Hash] transformer context
          # @option _env [Object] :_reserved reserved for transformer pipeline context
          # @return [void]
          def call(node_name:, node:, **_env)
            case node_name
            when 'img' then swap(node, Html::NoscriptImage.of(node))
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

          # Carries what the twin has ({Html::NoscriptImage.carried}); a lazy attribute goes only when the twin
          # supplies its replacement ({Html::NoscriptImage.replaced}), and a +srcset+ kept from the placeholder
          # only when it names a fetchable image.
          def swap(placeholder, twin)
            carried = Html::NoscriptImage.carried(placeholder, twin) || return
            Html::NoscriptImage.replaced(twin).each { placeholder.remove_attribute(_1) }
            carried.delete('srcset') unless own_srcset_usable?(carried, twin)
            Html::NoscriptImage::ATTRIBUTES.each do |name|
              carried[name] ? placeholder[name] = carried[name] : placeholder.remove_attribute(name)
            end
          end

          # The twin's own srcset, or a kept one that names a fetchable image.
          def own_srcset_usable?(carried, twin)
            !twin['srcset'].to_s.strip.empty? || AutoSource::ArticleRules::Image.best_from_srcsets(carried['srcset'])
          end
        end
      end
    end
  end
end
