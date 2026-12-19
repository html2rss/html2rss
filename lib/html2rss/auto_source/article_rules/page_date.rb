# frozen_string_literal: true

module Html2rss
  class AutoSource
    module ArticleRules
      ##
      # Sole owner of "publication date candidates in an article page's markup" (outside JSON-LD). Meta names
      # come from htmldate (Adrien Barbaresi, Apache-2.0): only its published names are read, so a modified date
      # (+article:modified_time+, +og:updated_time+, +dateModified+) is never taken as published. Article has no
      # modified field, so modified names have no reader. Matching is case-insensitive, as htmldate's is.
      module PageDate
        # Published-date meta names (+property+, +name+, +itemprop+), in precedence order. htmldate's +meta+
        # and +release_date+ are left out: one is too loose, the other is also a modified name.
        PUBLISHED_META_NAMES = %w[
          article:published_time og:published_time og:article:published_time article:published
          article:published_date article:publicationdate article:post_date article.published article.created
          article_date_original og:article:published og:datepublished og:pubdate og:publish_date
          og:question:published_time og:regdate datepublished datecreated dateposted date_published
          date_created published_time published_date published-date publisheddate publish_time publish_date
          publish-date publishdate publication_date originalpublicationdate parsely-pub-date rnews:datepublished
          dc.date dc.created dc.date.created dc.date.issued dc.date.publication dc:created dc:date
          dcterms.created dcterms.date dcterms.issued dcsext.articlefirstpublished citation_publication_date
          citation_date analyticsattributes.articledate bt:pubdate content_create_date
          cxenseparse:recs:publishtime displaydate doc_date field-name-post-date gentime
          mediator_published_time pdate ptime pubdate rbpubdate sailthru.date
          shareaholic:article_published_time twt-published-at video:release_date vr:published_time
          created date timestamp
        ].each_with_index.to_h.freeze
        # Elements that mark a published date in the body, in precedence order.
        ELEMENT_SELECTORS = ['[itemprop="datePublished"]', 'time[pubdate]', '.entry-date'].freeze

        class << self
          ##
          # @param document [Nokogiri::HTML5::Document] parsed article page
          # @return [Array<String>] raw published-date texts, best first: meta names by {PUBLISHED_META_NAMES}
          #   order, then {ELEMENT_SELECTORS} (+content+, +datetime+ or text)
          def candidates(document)
            (meta_values(document) + element_values(document)).uniq
          end

          private

          def meta_values(document)
            document.css('meta[content]').each_with_index.filter_map do |meta, index|
              rank = PUBLISHED_META_NAMES[meta_name(meta)]
              [rank, index, meta['content'].strip] if rank
            end.sort.map(&:last)
          end

          def meta_name(meta)
            (meta['property'] || meta['name'] || meta['itemprop']).to_s.strip.downcase
          end

          # An itemprop +content+ is written by the publisher; the +datetime+ of a +time+, +ins+ or +del+ is a date
          # only when valid ({Html::DatetimeValue}).
          def node_value(node)
            node['content'] || datetime_value(node) || node.text
          end

          def datetime_value(node)
            attribute = node['datetime']
            return attribute unless attribute && Html::DatetimeValue.applies_to?(node)

            Html::DatetimeValue.reading(attribute, node.text)
          end

          def element_values(document)
            ELEMENT_SELECTORS.flat_map do |selector|
              document.css(selector).map { |node| node_value(node).strip }
            end
          end
        end
      end
    end
  end
end
