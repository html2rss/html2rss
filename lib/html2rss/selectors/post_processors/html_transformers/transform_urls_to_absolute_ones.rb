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
            url = node_name == 'img' ? lazy_src(node) : node[url_attribute]
            resolved = Url.resolve_web(url, @base_url, web_only: false)
            node[url_attribute] = resolved.to_s if resolved
            absolutize_srcset(node) if node_name == 'img'
          end

          private

          IMAGE_RULES = AutoSource::ArticleRules::Image
          private_constant :IMAGE_RULES

          # An +img+'s +src+ is its lazy-image source when it has one: a placeholder +src+ gives way to +data-src+.
          def lazy_src(node) = IMAGE_RULES.lazy_src(node, node['src']) || node['src']

          # Resolves every +srcset+ candidate URL, keeping descriptors; a candidate that cannot resolve or whose
          # descriptors are invalid is dropped alone.
          def absolutize_srcset(node)
            srcset = node['srcset'] || return
            candidates = Html::Srcset.parse(srcset).filter_map do |candidate|
              resolved = Url.resolve_web(candidate.url, @base_url, web_only: false)
              [resolved, candidate.descriptor].reject { _1.to_s.empty? }.join(' ') if resolved
            end
            candidates.empty? ? node.remove_attribute('srcset') : node['srcset'] = candidates.join(', ')
          end
        end
      end
    end
  end
end
