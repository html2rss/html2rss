# frozen_string_literal: true

require 'cgi/escape'
require 'json'
require 'time'

module Html2rss
  module Syndication
    ##
    # Reads JSON Feed 1.0 and 1.1 (https://www.jsonfeed.org/version/1.1/) for {Parser}: the document, its
    # items' facts and its channel author. {Parser} owns the article hash shape; this module only names
    # where each JSON Feed member goes.
    #
    # An item's author is its first +authors+ entry (1.1), else its +author+ (1.0); its text is
    # +content_html+, else +content_text+, else +summary+; its date is +date_published+, else +date_modified+
    # (an unparsable date is absent); its URL is +url+, else +external_url+. +attachments+ are enclosures
    # (+mime_type+, +size_in_bytes+, +duration_in_seconds+) and the item image is +image+, else +banner_image+;
    # every URL resolves against the feed URL through {Url.resolve_web}.
    module JsonFeed
      # A document is a JSON Feed when its +version+ starts with this.
      VERSION_PREFIX = 'https://jsonfeed.org/version/'
      # {VERSION_PREFIX} as written in a body, with or without JSON-escaped slashes (PHP's +json_encode+ default).
      VERSION_MARKER = %r{https:\\?/\\?/jsonfeed\.org\\?/version\\?/}

      class << self
        ##
        # @param body [String]
        # @return [Boolean] whether the body starts with +{+ (after whitespace): the one rule for reading a body as
        #   a JSON object. A shape check, not a type decision: the MIME type stays header-only.
        def object_body?(body) = body.to_s.lstrip.start_with?('{')

        ##
        # @param body [String]
        # @return [Boolean] whether the body is a JSON object naming a JSON Feed version (cheap sniff, no parse)
        def looks_like?(body)
          object_body?(body) && body.match?(VERSION_MARKER)
        end

        ##
        # @param body [String]
        # @param base_url [String, Html2rss::Url, nil]
        # @yieldparam link [Html2rss::Url, nil] the item URL
        # @yieldparam media [Hash] see {.media}
        # @yieldparam facts [Hash] the {Parser} article members (+id+, +title+, +description+, +published_at+,
        #   +author+, +categories+)
        # @yieldreturn [Hash, nil] the article hash, nil to skip the item
        # @return [Feed] the items the block accepts and the channel facts
        # @raise [JSON::ParserError] see {.document}
        def parse(body, base_url:, &)
          document = document(body)
          articles = items(document).filter_map { |item| yield_item(item, base_url, author(document), &) }
          Feed.new(articles:, channel: channel(document))
        end

        private

        ##
        # @param body [String]
        # @return [Hash{String => Object}] the feed document
        # @raise [JSON::ParserError] on invalid JSON or JSON that is no JSON Feed object
        def document(body)
          document = JSON.parse(body)
          return document if document['version'].to_s.start_with?(VERSION_PREFIX)

          raise JSON::ParserError, 'JSON document is not a JSON Feed'
        end

        ##
        # @param document [Hash]
        # @return [Array<Hash>] the item objects (non-object entries dropped)
        def items(document)
          Array(document['items']).grep(Hash)
        end

        ##
        # @param document [Hash]
        # @return [ChannelFacts] the feed author, the only channel fact JSON Feed states
        def channel(document)
          ChannelFacts.new(author: author(document))
        end

        ##
        # @param node [Hash] a feed or item object
        # @return [String, nil] the first +authors+ name, else the +author+ name
        def author(node)
          people = Array(node['authors']).grep(Hash) + [node['author']].grep(Hash)
          people.filter_map { _1['name'] }.first
        end

        ##
        # @return [Array<String>] item tags that are strings
        def tags(item) = Array(item['tags']).grep(String)

        ##
        # @return [String, nil] +content_html+, else +content_text+ or +summary+ escaped to HTML
        def text(item)
          return item['content_html'] if item['content_html'].to_s.match?(/\S/)

          plain = %w[content_text summary].map { item[_1].to_s }.find { _1.match?(/\S/) }
          CGI.escapeHTML(plain) if plain
        end

        ##
        # @return [Time, nil]
        def published_at(item)
          %w[date_published date_modified].each do |key|
            return Time.iso8601(item[key].to_s)
          rescue ArgumentError
            next # blank or unparsable: try the next date
          end
          nil
        end

        ##
        # @param item [Hash]
        # @param base_url [String, Html2rss::Url, nil]
        # @return [Hash{Symbol => Object}] +enclosures+ and +image+ when present
        def media(item, base_url)
          files = Array(item['attachments']).grep(Hash).filter_map { file(_1, base_url) }
          image = [item['image'], item['banner_image']].filter_map { Url.resolve_web(_1, base_url) }.first
          { enclosures: files.uniq { _1[:url].to_s }, image: }.reject { |_, value| value.nil? || value == [] }
        end

        def yield_item(item, base_url, feed_author)
          link = [item['url'], item['external_url']].filter_map { Url.resolve_web(_1, base_url) }.first
          yield link, media(item, base_url),
                id: item['id'], title: item['title'], description: text(item), published_at: published_at(item),
                author: author(item) || feed_author, categories: tags(item)
        end

        def file(attachment, base_url)
          return unless (url = Url.resolve_web(attachment['url'], base_url))

          {
            url:, type: attachment['mime_type'].to_s.strip.then { _1 unless _1.empty? },
            bytes_length: Article::Enclosure.parse_size(attachment['size_in_bytes']),
            duration: Article::Enclosure.parse_duration(attachment['duration_in_seconds'])
          }.compact
        end
      end
    end
  end
end
