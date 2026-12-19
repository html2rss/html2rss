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
      # The standard's HTML patterns, upper case: each matches ASCII case-insensitively and must be followed by a
      # tag-terminating byte (space or +>+).
      HTML_PATTERNS = ['<!DOCTYPE HTML', '<HTML', '<HEAD', '<SCRIPT', '<IFRAME', '<H1', '<DIV', '<FONT', '<TABLE', '<A',
                       '<STYLE', '<TITLE', '<B', '<BODY', '<BR', '<P', '<!--'].map { |pattern| pattern.b.freeze }.freeze
      # The tag-terminating bytes: space and +>+.
      TAG_TERMINATORS = [0x20, 0x3E].freeze
      # The whitespace bytes skipped before an HTML pattern: tab, line feed, form feed, carriage return, space.
      LEADING_BYTES = [0x09, 0x0A, 0x0C, 0x0D, 0x20].freeze
      # RSS 1.0 namespaces both of which an +<rdf:RDF>+ root declares.
      RDF_NAMESPACES = %w[http://www.w3.org/1999/02/22-rdf-syntax-ns# http://purl.org/rss/1.0/].freeze
      private_constant :HTML_PATTERNS, :TAG_TERMINATORS, :LEADING_BYTES, :RDF_NAMESPACES, :RESOURCE_HEADER_BYTES

      class << self
        ##
        # @param mime_type [MimeType, nil] the parsed Content-Type
        # @return [Boolean] whether the body decides what the response is
        def sniff?(mime_type) = mime_type.nil? || GENERIC.include?(mime_type.essence)

        ##
        # @param body [String]
        # @return [Boolean] whether the body is HTML by the unknown-type patterns
        def html?(body)
          data = header(body)
          offset = 0
          offset += 1 while LEADING_BYTES.include?(data.getbyte(offset))
          HTML_PATTERNS.any? { |pattern| pattern_at?(data, offset, pattern) }
        end

        ##
        # @param body [String]
        # @return [Boolean] whether the body is an RSS, Atom or RDF feed: skipping comments, processing
        #   instructions and +<!...>+ declarations, the root is +<rss+, +<feed+ or an +<rdf:RDF+ declaring both
        #   RSS 1.0 namespaces
        def feed?(body)
          scanner = StringScanner.new(header(body).delete_prefix("\xEF\xBB\xBF".b))
          loop do
            scanner.skip(/[\t\n\r\x20]+/)
            return false unless scanner.skip(/</)

            skipped = markup_skipped?(scanner)
            return root_feed?(scanner) if skipped.nil?
            return false unless skipped
          end
        end

        private

        # Byte comparison, ASCII case-insensitive, then the terminating byte.
        def pattern_at?(data, offset, pattern)
          data.byteslice(offset, pattern.bytesize).upcase == pattern &&
            TAG_TERMINATORS.include?(data.getbyte(offset + pattern.bytesize))
        end

        def header(body) = body.to_s.byteslice(0, RESOURCE_HEADER_BYTES).to_s.b

        # @return [Boolean, nil] whether a comment, processing instruction or declaration was skipped to its end;
        #   nil when the scanner is at an element
        def markup_skipped?(scanner)
          if scanner.skip(/!--/) then skip_past?(scanner, '-->')
          elsif scanner.skip(/\?/) then skip_past?(scanner, '?>')
          elsif scanner.skip(/!/) then skip_past?(scanner, '>')
          end
        end

        # A string search (+StringScanner#skip_until+ takes only a Regexp before strscan 3.1).
        # @return [Boolean] whether +terminator+ was found; the scanner then sits after it
        def skip_past?(scanner, terminator)
          found = scanner.rest.index(terminator)
          scanner.pos += found + terminator.bytesize if found
          !found.nil?
        end

        def root_feed?(scanner)
          return true if scanner.match?(/rss|feed/)

          scanner.rest.start_with?('rdf:RDF') && RDF_NAMESPACES.all? { |namespace| scanner.rest.include?(namespace) }
        end
      end
    end
  end
end
