# frozen_string_literal: true

module Html2rss
  class Channel
    ##
    # Cuts the site suffix off a title, as Readability's +_getArticleTitle+ does: cut at the last
    # +" | "+, +" - "+, +" – "+, +" — "+ or +" » "+; when fewer than three words remain, keep what follows the
    # first separator instead. A result of four words or fewer is undone unless the separators were
    # hierarchical (+»+) and it drops exactly one word, so +Example Blog | Site+ stays whole.
    module SiteSuffix
      # A separator between title and site name.
      SEPARATOR = / [|\-–—»] /
      # A breadcrumb separator.
      HIERARCHICAL = / » /
      private_constant :SEPARATOR, :HIERARCHICAL

      class << self
        # @param title [String] squished title
        # @return [String] the title without its site suffix, or as given
        def strip(title)
          return title unless title.match?(SEPARATOR)

          cut = title[/\A(.*)#{SEPARATOR}/o, 1]
          cut = title[/\A.*?#{SEPARATOR}(.*)\z/o, 1] if WordCount.count(cut) < 3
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
