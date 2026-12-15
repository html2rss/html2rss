# frozen_string_literal: true

module Html2rss
  class Selectors
    module PostProcessors
      # HTML tree transformers used by selectors post-processing.
      module HtmlTransformers
        ##
        # Transformer that converts relative URLs to absolute URLs within specified HTML elements.
        class TransformUrlsToAbsoluteOnes
          # HTML tags and the URL-bearing attribute that should be normalized.
          URL_ELEMENTS_WITH_URL_ATTRIBUTE = {
            'a' => :href, # Visible link
            'img' => :src, # Visible image
            'iframe' => :src # Embedded frame (visible content)
          }.freeze

          # @param base_url [String, Html2rss::Url] base URL used to resolve relative links
          def initialize(base_url)
            @base_url = base_url
          end

          ##
          # Transforms URLs to absolute ones.
          #
          # @param node_name [String] node name currently being transformed
          # @param node [Nokogiri::XML::Node] node currently being transformed
          # @param _env [Hash] transformer context
          # @option _env [Object] :_reserved reserved for transformer pipeline context
          # @return [void]
          def call(node_name:, node:, **_env)
            return unless URL_ELEMENTS_WITH_URL_ATTRIBUTE.key?(node_name)

            url_attribute = URL_ELEMENTS_WITH_URL_ATTRIBUTE[node_name]
            url = node[url_attribute]
            resolved = Url.resolve_web(url, @base_url, web_only: false)
            node[url_attribute] = resolved.to_s if resolved
            absolutize_srcset(node) if node_name == 'img'
          end

          private

          IMAGE_RULES = AutoSource::ArticleRules::Image
          private_constant :IMAGE_RULES

          # Resolves every +srcset+ candidate URL, keeping descriptors; a candidate that cannot resolve or whose
          # descriptor is malformed is dropped alone.
          def absolutize_srcset(node)
            srcset = node['srcset'] || return
            candidates = []
            IMAGE_RULES.each_srcset_candidate(srcset) do |url, descriptor|
              resolved = Url.resolve_web(url, @base_url, web_only: false)
              if resolved && (descriptor.empty? || IMAGE_RULES.srcset_descriptor?(descriptor))
                candidates << (descriptor.empty? ? resolved : "#{resolved} #{descriptor}")
              end
            end
            candidates.empty? ? node.remove_attribute('srcset') : node['srcset'] = candidates.join(', ')
          end
        end
      end
    end
  end
end
