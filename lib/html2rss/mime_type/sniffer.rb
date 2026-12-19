# frozen_string_literal: true

module Html2rss
  class MimeType
    ##
    # What a response body is when its MIME type is missing, unparsable or generic, by the MIME Sniffing Standard:
    # - "identifying an unknown MIME type" for HTML (https://mimesniff.spec.whatwg.org/#identifying-a-resource-with-an-unknown-mime-type);
    # - "distinguishing if a resource is a feed or HTML" for RSS, Atom and RDF
    #   (https://mimesniff.spec.whatwg.org/#rules-for-distinguishing-if-a-resource-is-a-feed-or-html).
    #
    # The standard names no rule for JSON, so JSON is never sniffed. Both rules read the resource header: the first
    # {RESOURCE_HEADER_BYTES} bytes.
    module Sniffer
      # The essences the standard sniffs (a missing type is sniffed too): +text/plain+ and
      # +application/octet-stream+ are trusted, so a page served as either is not HTML.
      GENERIC = %w[unknown/unknown application/unknown */*].freeze
      # The standard's resource header length.
      RESOURCE_HEADER_BYTES = 1445
      # The standard's HTML patterns: each ends in a tag-terminating byte (space or +>+), case-insensitive.
      HTML_PATTERN = /\A(?:<!DOCTYPE\x20HTML|<HTML|<HEAD|<SCRIPT|<IFRAME|<H1|<DIV|<FONT|<TABLE|<A|<STYLE|<TITLE|<B|
                      <BODY|<BR|<P|<!--)[\x20>]/ix
      # The whitespace bytes skipped before an HTML pattern.
      LEADING = /\A[\t\n\f\r\x20]*/n
      # RSS 1.0 namespaces both of which an +<rdf:RDF>+ root declares.
      RDF_NAMESPACES = %w[http://www.w3.org/1999/02/22-rdf-syntax-ns# http://purl.org/rss/1.0/].freeze
      private_constant :HTML_PATTERN, :LEADING, :RDF_NAMESPACES, :RESOURCE_HEADER_BYTES

      class << self
        ##
        # @param mime_type [MimeType, nil] the parsed Content-Type
        # @return [Boolean] whether the body decides what the response is
        def sniff?(mime_type) = mime_type.nil? || GENERIC.include?(mime_type.essence)

        ##
        # @param body [String]
        # @return [Boolean] whether the body is HTML by the unknown-type patterns
        def html?(body) = header(body).sub(LEADING, '').match?(HTML_PATTERN)

        ##
        # @param body [String]
        # @return [Boolean] whether the body is an RSS, Atom or RDF feed: skipping comments, processing
        #   instructions and +<!...>+ declarations, the root is +<rss+, +<feed+ or an +<rdf:RDF+ declaring both
        #   RSS 1.0 namespaces
        def feed?(body)
          scanner = StringScanner.new(header(body).sub(/\A\xEF\xBB\xBF/n, ''))
          loop do
            scanner.skip(/[\t\n\r\x20]+/)
            return false unless scanner.skip(/</)

            skipped = markup_skipped?(scanner)
            return root_feed?(scanner) if skipped.nil?
            return false unless skipped
          end
        end

        private

        def header(body) = body.to_s.byteslice(0, RESOURCE_HEADER_BYTES).to_s.b

        # @return [Boolean, nil] whether a comment, processing instruction or declaration was skipped to its end;
        #   nil when the scanner is at an element
        def markup_skipped?(scanner)
          if scanner.skip(/!--/) then !scanner.skip_until(/-->/).nil?
          elsif scanner.skip(/\?/) then !scanner.skip_until(/\?>/).nil?
          elsif scanner.skip(/!/) then !scanner.skip_until(/>/).nil?
          end
        end

        def root_feed?(scanner)
          return true if scanner.match?(/rss|feed/)

          scanner.rest.start_with?('rdf:RDF') && RDF_NAMESPACES.all? { |namespace| scanner.rest.include?(namespace) }
        end
      end
    end
  end
end
