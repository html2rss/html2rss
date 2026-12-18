# frozen_string_literal: true

module Html2rss
  module Html
    ##
    # Case-insensitive DOM wire matching for MIME types, tag names, and link relations, plus file-link hrefs.
    module Probe
      # Canonical MIME type strings for script and alternate link matching.
      APPLICATION_LD_JSON = 'application/ld+json'
      # @see #mime_match?
      APPLICATION_JSON = 'application/json'
      # @see #mime_match?
      APPLICATION_JSON_OEMBED = 'application/json+oembed'
      # @see #mime_match?
      APPLICATION_RSS_XML = 'application/rss+xml'
      # @see #mime_match?
      APPLICATION_ATOM_XML = 'application/atom+xml'
      # @see #mime_match?
      APPLICATION_RDF_XML = 'application/rdf+xml'
      # Every syndication format advertised by +link[rel=alternate]+ (RSS 2.0, Atom, RSS 1.0 / RDF).
      FEED_MIME_TYPES = [APPLICATION_RSS_XML, APPLICATION_ATOM_XML, APPLICATION_RDF_XML].freeze

      # A link to a file: its path (before any query or fragment) ends, in any case, in a downloadable
      # document or archive extension (+.pdf+, +.zip+, +.tar.gz+, +.tgz+) or an audio or video one
      # ({Article::Enclosure::MEDIA_TYPES}), such as an episode's download link.
      FILE_LINK = /
        \A[^?\#]*\.
        (?:pdf|zip|tar\.gz|tgz|#{Regexp.union(Article::Enclosure::MEDIA_TYPES.keys).source})
        (?:[?\#]|\z)
      /ix

      class << self
        ##
        # @param href [String, nil] an anchor's +href+
        # @return [Boolean] whether it names a downloadable file ({FILE_LINK})
        def file_link?(href) = href.to_s.match?(FILE_LINK)

        ##
        # @param string [String, Symbol, #to_s] wire value
        # @return [String] folded comparison key
        def fold(string)
          string.to_s.downcase
        end

        ##
        # @param node [Nokogiri::XML::Node]
        # @return [String] folded element name
        def tag(node)
          name = node.name
          return fold(name) unless name.is_a?(String)
          return name if name.ascii_only? && !name.match?(/[A-Z]/)

          fold(name)
        end

        ##
        # @param actual [String, Symbol, #to_s, nil] observed MIME type
        # @param expected [Array<String>] canonical MIME types to match
        # @return [Boolean] whether the essence of +actual+ ({MimeType}) is one of +expected+
        def mime_match?(actual, *expected)
          essence = MimeType.essence(actual)
          !essence.nil? && expected.any? { |candidate| essence == MimeType.essence(candidate) }
        end

        ##
        # @param doc [Nokogiri::XML::Node]
        # @param mime_types [Array<String>] optional MIME filters (folded once per call)
        # @return [Array<Nokogiri::XML::Element>]
        def scripts(doc, *mime_types)
          return doc.css('script') if mime_types.empty?

          allowed = mime_types.to_set { |mime| MimeType.essence(mime) }
          doc.css('script').select { |script| allowed.include?(MimeType.essence(script['type'])) }
        end

        ##
        # @param doc [Nokogiri::XML::Node]
        # @param rel [String] link rel token
        # @param mime [String, nil] optional MIME filter
        # @return [Array<Nokogiri::XML::Element>]
        def alternate_links(doc, rel:, mime: nil)
          nodes = doc.css(%(link[rel~="#{rel}"][href]))
          return nodes if mime.nil?

          nodes.select { |node| mime_match?(node['type'], mime) }
        end
      end
    end
  end
end
