# frozen_string_literal: true

module Html2rss
  module Syndication
    ##
    # The one owner of which feed links a page advertises ({Discovery}, {RequestService::FeedAdvertisement},
    # {AutoSource::Scraper::NativeFeed} and {Curation::PageProbe} all read it). It reads feed hints:
    # +<link rel="alternate">+ elements anywhere in the document (not only +<head>+), +<a href>+ links that
    # look like feed URLs, and a +<meta http-equiv=refresh>+ target. Only the alternates count as
    # advertised (and so may leave the page origin); anchors and the refresh target stay same-origin.
    #
    # +rel+ is read as case-insensitive tokens and +type+ as a case-insensitive media type without its
    # parameters (+; charset=+). A link is a feed when its type is RSS, Atom, RDF or JSON Feed
    # ({FEED_TYPES}; +application/json+ counts only here, on a +rel=alternate+ link). Comment feeds and
    # REST endpoints ({SKIPPED}) are never feeds.
    module AlternateLinks
      # An alternate +<link>+: where it points, its +title+ attribute (empty when absent) and its
      # canonical media type from {FEED_TYPES}.
      Link = Data.define(:href, :title, :mime_type)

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
      # The most body +<link rel="alternate">+ feeds one page contributes (after the skip rule), so page content
      # cannot use up the session budget on hosts it chooses.
      BODY_LIMIT = 3
      # Scheme and host of an absolute href: {SKIPPED} reads path, query and title, never the host.
      AUTHORITY = %r{\A(?:[a-z][a-z0-9+.-]*:)?//[^/?\#]*}i

      LOOSE_TYPE = /rss|atom|rdf/i
      LOOSE_HREF = /rss|atom|feed|\.xml/i
      private_constant :LOOSE_TYPE, :LOOSE_HREF

      class << self
        ##
        # @param doc [Nokogiri::XML::Node] parsed HTML document
        # @return [Array<Link>] feed alternates: those in +<head>+ first, then up to {BODY_LIMIT} from elsewhere,
        #   each group in document order, any number per type
        def from_document(doc)
          head, body = doc.css('link[href]').partition { |node| node.ancestors('head').any? }
          (links(head) + links(body).first(BODY_LIMIT))
        end

        ##
        # The looser claim for a page whose alternates are not typed as feeds.
        #
        # @param doc [Nokogiri::XML::Node] parsed HTML document
        # @return [Array<String>] hrefs of alternate links typed RSS/Atom/RDF or naming rss, atom, feed or +.xml+
        def loose_hrefs(doc)
          doc.css('link[href]').filter_map do |node|
            href = node['href'].strip
            next unless alternate?(node['rel']) && !href.empty? && !skipped?(href, node['title'])

            href if LOOSE_TYPE.match?(node['type']) || LOOSE_HREF.match?(href)
          end
        end

        ##
        # @param doc [Nokogiri::XML::Node] parsed HTML document
        # @param page [Html2rss::Url] the page: anchors off its origin are dropped before the cap
        # @return [Array<Html2rss::Url>] up to {ANCHOR_LIMIT} same-origin web +<a href>+ URLs shaped like a feed
        #   URL, in document order
        def anchor_urls(doc, page)
          urls = feed_shaped_hrefs(doc).filter_map { |href| Url.resolve_web(href, page) }
          urls.uniq.select { |url| RequestService::Policy.same_origin?(url, page) }.first(ANCHOR_LIMIT)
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
          target = content[/\A[^;,]*[;,]\s*(?:url\s*=\s*)?["']?([^"']*)/i, 1].to_s.rstrip
          target unless target.empty?
        end

        def feed_shaped_hrefs(doc)
          hrefs = doc.css('a[href]').map { |node| node['href'].strip.sub(/#.*/m, '') }
          hrefs.select { |href| ANCHOR_FEED.match?(href) && !SITEMAP.match?(href) && !skipped?(href) }
        end

        def links(nodes)
          nodes.filter_map { |node| alternate?(node['rel']) && link(node['href'], node['title'], node['type']) }
        end

        def skipped?(href, title = nil) = SKIPPED.match?("#{href.sub(AUTHORITY, '')} #{title}")

        def alternate?(rel) = rel.to_s.downcase.split.include?('alternate')

        def link(href, title, type)
          href = href.strip
          mime_type = FEED_TYPES.find { |mime| Html::Probe.mime_match?(type, mime) }
          return if href.empty? || mime_type.nil? || skipped?(href, title)

          Link.new(href:, title: title.to_s.strip, mime_type:)
        end
      end
    end
  end
end
