# frozen_string_literal: true

module Html2rss
  class AutoSource
    module LinkDestination
      ##
      # The permalink shape one page's article list shares, and the links that break it. Where nearly every
      # item URL ends in an article id (`-9.7465438`, `-40614988`, `~b1b1abe9`), a link without one is a
      # section, tag, editorial landing or off-site click-through the page placed among its cards, whatever
      # words its path uses. Route words are never read, so the rule holds in every language.
      # {Cleanup} owns what to do with a stray.
      class PermalinkFamily
        # Final path segment carrying an article id: a long digit run (a year or short category number is
        # not one) or a `~`-prefixed token.
        ID_SEGMENT = /\d{5,}|~\w{6,}\z/

        # Fewest items and share that make an id-bearing shape the page's family.
        MIN_ITEMS = 8
        MIN_SHARE = 0.8

        # @param urls [Array<Html2rss::Url>] the item URLs of one page's list
        # @return [PermalinkFamily]
        def self.of(urls) = new(urls)

        # @param urls [Array<Html2rss::Url>]
        def initialize(urls)
          carrying = urls.count { id?(_1) }
          @id_family = urls.size >= MIN_ITEMS && carrying >= urls.size * MIN_SHARE
        end

        # @param url [Html2rss::Url]
        # @return [Boolean] true when the page's items carry an article id and +url+ has none
        def stray?(url) = @id_family && !id?(url)

        private

        def id?(url) = url.decoded_path_segments.last.to_s.match?(ID_SEGMENT)
      end
    end
  end
end
