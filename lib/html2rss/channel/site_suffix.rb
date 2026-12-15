# frozen_string_literal: true

module Html2rss
  class Channel
    ##
    # Cuts the site suffix off a title, as Readability's +_getArticleTitle+ does: cut at the last
    # +" | "+, +" - "+, +" – "+, +" — "+ or +" » "+; when fewer than three words remain, keep what follows the
    # first separator instead. A result of four words or fewer is undone unless the separators were
    # hierarchical (+»+) and it drops exactly one word, so +Example Blog | Site+ stays whole.
    module SiteSuffix
      # A separator between title and site name: always three characters, so a match is found in linear time.
      SEPARATOR = / [|\-–—»] /
      # Characters in {SEPARATOR}.
      SEPARATOR_LENGTH = 3
      # A breadcrumb separator.
      HIERARCHICAL = / » /
      private_constant :SEPARATOR, :SEPARATOR_LENGTH, :HIERARCHICAL

      class << self
        # @param title [String] squished title
        # @return [String] the title without its site suffix, or as given
        def strip(title)
          return title unless (last = title.rindex(SEPARATOR))

          cut = title[0, last]
          cut = title[(title.index(SEPARATOR) + SEPARATOR_LENGTH)..] if WordCount.count(cut) < 3
          keep?(title, cut) ? cut : title
        end

        private

        def keep?(title, cut)
          words = WordCount.count(cut)
          words > 4 || (title.match?(HIERARCHICAL) && words == WordCount.count(title) - 1)
        end
      end
    end
  end
end
