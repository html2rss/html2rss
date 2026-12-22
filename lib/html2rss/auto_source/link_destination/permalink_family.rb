# frozen_string_literal: true

module Html2rss
  class AutoSource
    module LinkDestination
      ##
      # The permalink shape one page's article list shares, and the links that break it. Two shapes:
      # - id: nearly every item URL ends in an article id (`-9.7465438`, `-40614988`, `~b1b1abe9`); a link
      #   without one is a section, tag, editorial landing or off-site click-through placed among the cards.
      # - directory: most items live in one directory (`/news/article/<slug>`); a link with a bare tail one
      #   or more levels above it (`/news/247`, `/science`) is a section hub of that family.
      # Route words are never read, so the rules hold in every language.
      # {Cleanup} owns what to do with a stray.
      class PermalinkFamily
        # Final path segment carrying an article id: a long digit run (a year or short category number is
        # not one) or a `~`-prefixed token.
        ID_SEGMENT = /\d{5,}|~\w{6,}\z/

        # A bare tail: fewer than this many words and no id (a three-word slug may be a real headline).
        SLUG_WORDS = 3

        # Fewest items that make a shape the page's family.
        MIN_ITEMS = 8

        # Share of the list a shape must hold to be the page's family.
        MIN_SHARE = 0.8

        # @param urls [Array<Html2rss::Url>] the item URLs of one page's list
        # @return [PermalinkFamily]
        def self.of(urls) = new(urls)

        # @param urls [Array<Html2rss::Url>]
        def initialize(urls)
          @id_family = dominant?(urls, urls.count { id?(_1) })
          @directory = dominant_directory(urls)
        end

        # @param url [Html2rss::Url]
        # @return [Boolean] true when the page's items carry an article id and +url+ has none
        def stray?(url) = (@id_family && !id?(url)) || section_hub?(url)

        private

        def dominant?(urls, count) = urls.size >= MIN_ITEMS && count >= urls.size * MIN_SHARE

        # The parent directory most items share, when one holds a clear majority.
        def dominant_directory(urls)
          return if urls.empty?

          directory, count = urls.map { parent(_1) }.tally.max_by(&:last)
          directory if directory.any? && dominant?(urls, count)
        end

        def parent(url) = url.decoded_path_segments[0...-1]

        # A bare-tailed link whose directory sits above the family's directory.
        def section_hub?(url)
          return false unless @directory

          parent = parent(url)
          parent.size < @directory.size && @directory.first(parent.size) == parent &&
            url.decoded_path_segments.any? && bare_tail?(url)
        end

        def bare_tail?(url) = !id?(url) && url.decoded_path_segments.last.split(/[-_]/).size < SLUG_WORDS

        def id?(url) = url.decoded_path_segments.last.to_s.match?(ID_SEGMENT)
      end
    end
  end
end
