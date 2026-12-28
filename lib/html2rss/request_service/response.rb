# frozen_string_literal: true

require 'nokogiri'

module Html2rss
  class RequestService
    ##
    # To be used by strategies to provide their response.
    # rubocop:disable-next Metrics/ClassLength -- transport, capture and redirect fields stay co-located
    class Response
      # Default when a strategy does not attach transport telemetry.
      EMPTY_TRANSPORT_META = {}.freeze
      # Default when a strategy does not capture sub-resource responses.
      EMPTY_CAPTURED_RESPONSES = [].freeze
      # Default when a strategy returns no cookies.
      EMPTY_COOKIES = {}.freeze

      # Essences that name a syndication feed; the other XML types are feeds only when the body says so.
      FEED_ESSENCES = %w[application/rss+xml application/atom+xml application/rdf+xml].freeze
      # The element that sets the document base URL: the first +<base>+ with an +href+ in tree order. The HTML5
      # tree already leaves a +base+ inside +iframe+, +textarea+ or +title+ as text and one inside +svg+ in the SVG
      # namespace; Nokogiri keeps +template+ content as children and parses +noscript+ as markup, so those two
      # stay inert here (as in a browser with scripting on).
      BASE_ELEMENT = '//base[@href][not(ancestor::template or ancestor::noscript)]'
      private_constant :BASE_ELEMENT, :FEED_ESSENCES

      ##
      # @param capture [Hash] captured response hash (+'url'+ or +:url+)
      # @return [String, nil] scheme, host and path only (no credentials, query or fragment)
      def self.redacted_endpoint(capture)
        raw = capture['url'] || capture[:url]
        uri = URI::RFC3986_PARSER.parse(raw.to_s)
        return unless uri.scheme && uri.host

        path = uri.path
        "#{uri.scheme}://#{uri.host}#{"/#{path.delete_prefix('/')}" unless path.empty?}"
      rescue URI::InvalidURIError
        nil
      end

      ##
      # @param body [String] the body of the response
      # @param url [Html2rss::Url] the final request URL
      # @param headers [Hash] the headers of the response
      # @param status [Integer, nil] the HTTP status code when available
      # @param transport_meta [Hash] allowlisted upstream telemetry (frozen when present)
      # @param captured_responses [Array<Hash>] JSON XHR/fetch bodies captured during browser scrapes
      # @param cookies [Hash{String => String}] cookies earned during the scrape (session credentials; never log)
      # @param cache_age [Integer, nil] seconds since fetch when served from {ResponseCache}; nil when fetched live
      # @param redirects [Integer] HTTP redirects the transport followed to reach +url+ (0 when it cannot tell)
      # rubocop:disable-next Metrics/ParameterLists -- transport + capture fields stay co-located
      def initialize(body:, url:, headers: {}, status: nil, transport_meta: EMPTY_TRANSPORT_META,
                     captured_responses: EMPTY_CAPTURED_RESPONSES, cookies: EMPTY_COOKIES, cache_age: nil,
                     redirects: 0)
        @body = body
        @cache_age = cache_age
        @redirects = redirects

        @headers = (headers || {}).transform_keys(&:to_s)
        @status = status
        @url = url
        @transport_meta = freeze_or(transport_meta, EMPTY_TRANSPORT_META)
        @cookies = freeze_or(cookies, EMPTY_COOKIES)
        @captured_responses = freeze_or(captured_responses, EMPTY_CAPTURED_RESPONSES)
      end

      # @return [String] the raw body of the response
      attr_reader :body

      # @return [Hash{String => Object}] the headers of the response
      attr_reader :headers

      # @return [Integer, nil] the HTTP status code when known
      attr_reader :status

      # @return [Html2rss::Url] the URL of the response
      attr_reader :url

      ##
      # The document base URL (WHATWG) that relative references in the body resolve against: the first
      # +<base href>+ of an HTML body in tree order (one inside +template+, +noscript+, +iframe+, +textarea+,
      # +title+ or +svg+ does not count) resolved against {#url}, when that is http(s); otherwise {#url}
      # (no +<base>+, an empty +href+, a +javascript:+ or +data:+ one, or a non-HTML body). {Selectors} reads it
      # to resolve item links and enclosures, and {Channel} to resolve the +og:image+; auto-source, pagination,
      # discovery and every request keep {#url}.
      #
      # @return [Html2rss::Url] the URL a selector config's relative references resolve against
      def base_url
        @base_url ||= document_base_url
      end

      # @return [Hash] allowlisted upstream transport telemetry
      attr_reader :transport_meta

      # @return [Array<Hash>] captured JSON XHR/fetch responses (empty when unsupported)
      attr_reader :captured_responses

      # @return [Hash{String => String}] cookies earned during the scrape (empty when unsupported)
      attr_reader :cookies

      # @return [Integer, nil] seconds since fetch when served from {ResponseCache}; nil when fetched live
      attr_reader :cache_age

      # @return [Integer] HTTP redirects followed to reach {#url}; {FeedPipeline::RefreshFollow} charges them
      #   with its meta-refresh hops against +max_redirects+
      attr_reader :redirects

      # @param cache_age [Integer, nil] cache age of the copy (defaults to this response's)
      # @return [Response] an independent copy that shares no parsed document with this one
      def replica(cache_age: @cache_age)
        self.class.new(body: body.dup, url:, headers:, status:, transport_meta:, captured_responses:, cookies:,
                       cache_age:, redirects:)
      end

      # @param name [String] header name, lowercase; an exact key wins over a differently cased one
      # @return [Object, nil] header value when present
      def header(name)
        headers.fetch(name) do
          headers.find { |key, _value| key.casecmp?(name) }&.last
        end
      end

      # @return [Boolean] whether the status is unknown (local file, browser scrape) or 2xx
      def successful? = status.nil? || status.between?(200, 299)

      # @return [String] normalized content type header value
      def content_type = header('content-type').to_s

      # @return [MimeType, nil] the parsed Content-Type; nil when it is missing or not a MIME type
      def mime_type
        return @mime_type if defined?(@mime_type)

        @mime_type = MimeType.parse(content_type)
      end

      # @return [Boolean] whether the response is JSON: a JSON MIME type, from the header alone because the MIME
      #   Sniffing Standard has no rule that reads JSON from a body
      def json_response? = kind == :json

      # @return [Boolean] whether the response is HTML: an HTML MIME type, or a body the standard's unknown-type
      #   patterns read as HTML when the header is missing or generic
      def html_response? = kind == :html

      # @return [Boolean] whether the response is RSS/Atom/RDF or a JSON Feed (a JSON response whose object names a
      #   JSON Feed version). A feed MIME type is trusted; an XML or missing or generic one is checked against the
      #   standard's feed rules.
      def feed_response?
        return @feed_response if defined?(@feed_response)

        @feed_response = kind == :feed || (kind == :json && Syndication::JsonFeed.looks_like?(body_head))
      end

      ##
      # @return [Nokogiri::HTML5::Document, Hash] the parsed body of the response, frozen object
      # @raise [UnsupportedResponseContentType] if the content type is not supported
      # @raise [MalformedResponse] if a JSON response does not parse
      def parsed_body
        @parsed_body ||= if html_response?
                           parse_html_document
                         elsif json_response?
                           JSON.parse(body, symbolize_names: true).freeze
                         else
                           raise UnsupportedResponseContentType, unsupported_message
                         end
      rescue JSON::ParserError
        raise MalformedResponse, "Response labelled #{mime_type.essence} is not valid JSON"
      end

      private

      # The first KiB as bytes: slicing before +.b+ copies only the head, and +.b+ keeps the match safe on a
      # multibyte cut.
      def body_head = body.to_s.byteslice(0, 1024).b

      # @return [Html2rss::Url] the first usable +<base href>+ resolved against {#url}, else {#url}
      def document_base_url
        href = parsed_body.at_xpath(BASE_ELEMENT)&.[]('href') if html_response?
        Url.resolve_web(href, url) || url
      end

      def freeze_or(value, default) = value.nil? || value.empty? ? default : value.freeze

      def parse_html_document
        Nokogiri::HTML5(decoded_html_body).tap { |doc| doc.xpath('//comment()').each(&:remove) }.freeze
      end

      def decoded_html_body = Charset.decode(body.to_s, mime_type&.parameter('charset'))

      # The response's kind: +:html+, +:json+, +:feed+ or +:unsupported+. An explicit, specific Content-Type
      # decides; the body is read only when the header is missing, unparsable or generic.
      def kind
        @kind ||= if MimeType::Sniffer.sniff?(mime_type) then sniffed_kind
                  elsif mime_type.html? then :html
                  elsif mime_type.json? then :json
                  elsif feed_mime_type? then :feed
                  else :unsupported
                  end
      end

      # A feed MIME type is trusted; any other XML type is a feed only when its body is one.
      def feed_mime_type?
        FEED_ESSENCES.include?(mime_type.essence) || (mime_type.xml? && MimeType::Sniffer.feed?(body))
      end

      def sniffed_kind
        return :html if MimeType::Sniffer.html?(body)

        MimeType::Sniffer.feed?(body) ? :feed : :unsupported
      end

      def unsupported_message
        label = content_type.empty? ? 'missing Content-Type' : "Content-Type #{content_type.inspect}"
        "Unsupported response type (#{label}): expected HTML, JSON or a feed; a Content-Type is trusted"
      end
    end
  end
end
