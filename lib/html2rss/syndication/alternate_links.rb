# frozen_string_literal: true

module Html2rss
  module Syndication
    ##
    # Reads feed hints from a page for {Discovery}: +<link rel="alternate">+ elements anywhere in the
    # document (not only +<head>+), +<a href>+ links that look like feed URLs, and a +<meta http-equiv=refresh>+
    # target.
    #
    # +rel+ is read as case-insensitive tokens and +type+ as a case-insensitive media type without its
    # parameters (+; charset=+). A link is a feed when its type is RSS, Atom, RDF or JSON Feed
    # ({FEED_TYPES}; +application/json+ counts only here, on a +rel=alternate+ link). Comment feeds and
    # REST endpoints ({SKIPPED}) are never feeds.
    module AlternateLinks
      # An alternate +<link>+: where it points and its +title+ attribute (empty when absent).
      Link = Data.define(:href, :title)

      # Media types of a feed alternate: RSS, Atom, RDF and JSON Feed (+application/json+ is the type
      # servers often give a JSON Feed).
      FEED_TYPES = [*Html::Probe::FEED_MIME_TYPES, 'application/feed+json', Html::Probe::APPLICATION_JSON].freeze
      # Comment feeds and REST endpoints (WordPress +wp-json+ and +rest_route+) are not site feeds.
      SKIPPED = %r{\bcomments\b|/wp-json/|[?&]rest_route=}i
      # +<a href>+ shapes of a feed URL: a feed file extension, Blogger's default feed, WordPress's
      # +?feed=rss2+ and Typo3's +?type=100+.
      ANCHOR_FEED = %r{\.(?:atom|rdf|rss|xml)\z|feeds/posts/default|[?&]feed=rss2\b|[?&]type=100\b}i
      # A sitemap is +.xml+ but no feed.
      SITEMAP = /sitemap/i
      # The most +<a href>+ feed links one page contributes: each becomes a probe request.
      ANCHOR_LIMIT = 5

      LINK_TAG_RE = /<link\b[^>]*>/i
      HREF_RE = /\bhref\s*=\s*["']([^"']+)["']/i
      TYPE_RE = /\btype\s*=\s*["']([^"']+)["']/i
      REL_RE = /\brel\s*=\s*["']([^"']+)["']/i
      TITLE_RE = /\btitle\s*=\s*["'][^"']*["']/i
      private_constant :LINK_TAG_RE, :HREF_RE, :TYPE_RE, :REL_RE, :TITLE_RE

      class << self
        ##
        # @param doc [Nokogiri::XML::Node] parsed HTML document
        # @return [Array<Link>] feed alternates in document order, any number per type
        def from_document(doc)
          doc.css('link[href]').filter_map do |node|
            next unless alternate?(node['rel'])

            link(node['href'], node['title'], node['type'])
          end
        end

        ##
        # @param html [String] raw HTML
        # @return [Array<String>] hrefs of alternate links that look like feeds (typed as one, or an href
        #   naming rss, atom, feed or +.xml+)
        def hrefs(html)
          html.scan(LINK_TAG_RE).filter_map { |tag| feed_href(tag) }
        end

        ##
        # @param doc [Nokogiri::XML::Node] parsed HTML document
        # @return [Array<String>] up to {ANCHOR_LIMIT} +<a href>+ values shaped like a feed URL, in document order
        def anchor_hrefs(doc)
          hrefs = doc.css('a[href]').map { |node| node['href'].strip.sub(/#.*/m, '') }
          hrefs.select { |href| ANCHOR_FEED.match?(href) && !SITEMAP.match?(href) && !SKIPPED.match?(href) }
               .uniq.first(ANCHOR_LIMIT)
        end

        ##
        # @param doc [Nokogiri::XML::Node] parsed HTML document
        # @return [String, nil] the target of the first +<meta http-equiv=refresh>+ naming one
        def refresh_href(doc)
          doc.css('meta[http-equiv][content]').each do |node|
            next unless node['http-equiv'].strip.casecmp?('refresh')

            target = refresh_target(node['content'])
            return target if target
          end
          nil
        end

        private

        # "5; url=/x", "0;URL='/x'" and "0, /x" all name /x.
        def refresh_target(content)
          target = content.to_s[/\A[^;,]*[;,]\s*(?:url\s*=\s*)?["']?([^"']*)/i, 1].to_s.strip
          target unless target.empty?
        end

        def alternate?(rel) = rel.to_s.downcase.split.include?('alternate')

        def feed_type?(type) = Html::Probe.mime_match?(type, *FEED_TYPES)

        def link(href, title, type)
          href = href.strip
          return if href.empty? || !feed_type?(type) || SKIPPED.match?("#{href} #{title}")

          Link.new(href:, title: title.to_s.strip)
        end

        def feed_href(tag)
          return unless alternate?(tag[REL_RE, 1])

          href = tag[HREF_RE, 1].to_s.strip
          return if href.empty? || SKIPPED.match?("#{href} #{tag[TITLE_RE]}")

          type = tag[TYPE_RE, 1]
          href if feed_type?(type) || syndication_type?(type) || href.match?(/rss|atom|feed|\.xml/i)
        end

        def syndication_type?(type)
          type.to_s.match?(/rss|atom|rdf/i)
        end
      end
    end
  end
end
