# frozen_string_literal: true

require 'date'

module Html2rss
  class AutoSource
    module LinkDestination
      ##
      # The permalink shape one page's article list shares, and the links that break it. Two shapes:
      # - id: nearly every item URL carries an article id (`-9.7465438`, `-40614988`, `~b1b1abe9`); a link
      #   without one that also looks like a hub (a bare tail, or shallower than the id family) is a section,
      #   tag, landing or click-through placed among the cards. A long headline slug stays.
      # - directory: most items live in one directory (`/news/article/<slug>`); a link with a bare tail
      #   above it (`/news/247`, `/science`) is a section hub of that family.
      # Route words are never read, so the rules hold in every language.
      # {Cleanup} owns what to do with a stray.
      class PermalinkFamily
        # Id at a token boundary of the final segment: a trailing or leading run of 5+ digits (a year or short
        # category number is not one; a mid-slug number such as `covid19-update-123456-live` is not either), or
        # a trailing `~token`.
        ID_SEGMENT = /(?<!\p{Alnum})\d{5,}\z|\A\d{5,}(?!\p{Alnum})|~\w{6,}\z/
        # A bare digit run of this width that is a valid calendar date is a date, not an id.
        DATE_RUN = /\A(\d{4})(\d{2})(\d{2})\z/
        # Split a path segment into words for {WordCount}.
        WORD_BREAK = /[-_.~]/

        # Fewest items that make a shape the page's family: the 58-page replay sweep showed no stable shape
        # on shorter lists.
        MIN_ITEMS = 8

        # Share of the list a shape must hold to be the page's family: the 58-page replay sweep kept every
        # good page's items at 0.8, and pages below it had no clean shape.
        MIN_SHARE = 0.8

        # @param urls [Array<Html2rss::Url>] the item URLs of one page's list (page-derived items only)
        # @return [PermalinkFamily]
        def self.of(urls) = new(urls)

        # @param urls [Array<Html2rss::Url>]
        def initialize(urls)
          @id_depth = id_depth(urls)
          @directory = dominant_directory(urls)
        end

        # @param url [Html2rss::Url]
        # @return [Boolean] true when +url+ breaks the page's permalink shape and looks like a hub
        def stray?(url)
          segments = url.decoded_path_segments
          return false if segments.empty?

          id_stray?(segments) || section_hub?(segments)
        end

        private

        def dominant?(total, count) = total >= MIN_ITEMS && count >= total * MIN_SHARE

        # The common depth of the id-bearing items, when they form the family.
        def id_depth(urls)
          depths = urls.filter_map { id_depth_of(_1.decoded_path_segments) }
          depths.tally.max_by(&:last)&.first if dominant?(urls.size, depths.size)
        end

        # Depth of the segment that carries the id (the id of `/story-12345/amp` sits on the story).
        def id_depth_of(segments)
          return if segments.empty?
          return segments.size if id?(segments.last)

          segments.size - 1 if segments.size > 1 && bare?(segments.last) && id?(segments[-2])
        end

        def id_stray?(segments)
          @id_depth && !id_depth_of(segments) && (bare?(segments.last) || segments.size < @id_depth)
        end

        # The parent directory most items share, when one holds a clear majority.
        def dominant_directory(urls)
          return if urls.empty?

          directory, count = urls.map { _1.decoded_path_segments[0...-1] }.tally.max_by(&:last)
          directory if directory.any? && dominant?(urls.size, count)
        end

        # A bare-tailed link shallower than the family, in a directory above it.
        def section_hub?(segments)
          return false unless @directory

          parent = segments[0...-1]
          segments.size <= @directory.size && @directory.first(parent.size) == parent &&
            !id?(segments.last) && bare?(segments.last)
        end

        def id?(segment)
          return false unless segment.match?(ID_SEGMENT)

          run = segment[/\d{8}\z|\A\d{8}/]
          !(run && date?(run))
        end

        def date?(run)
          year, month, day = DATE_RUN.match(run).captures.map(&:to_i)
          year.between?(1900, 2100) && Date.valid_date?(year, month, day)
        end

        # Fewer words than a title needs ({Cleanup::MIN_WORDS}, counted by {WordCount}).
        def bare?(segment) = !WordCount.at_least?(segment.gsub(WORD_BREAK, ' '), Cleanup::MIN_WORDS)
      end
    end
  end
end
