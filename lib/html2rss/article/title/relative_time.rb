# frozen_string_literal: true

module Html2rss
  class Article
    module Title
      ##
      # Assembles the relative-time phrase of a teaser (+5 minutes ago+, +vor 3 Stunden+) into the two title
      # rules that drop it. The words are the +relative_time+ vocabulary concept ({Vocabulary}), read through the
      # page's {Rules}; its fragments write the amount as +\d+ +.
      module RelativeTime
        # Makes the +\d+ amount of a fragment optional: some pages fill it in with script, leaving
        # +minutes ago+ in the markup.
        OPTIONAL_AMOUNT = [/\\d\+/, '\\d*'].freeze
        private_constant :OPTIONAL_AMOUNT

        # @param relative [String] the +relative_time+ alternatives
        # @return [Regexp, String] a phrase that is a whole kicker piece (it ends the text or meets a separator),
        #   with or without its amount
        def self.kicker_noise(relative)
          /(?:#{relative.gsub(*OPTIONAL_AMOUNT)})(?=[[:space:]]*(?:#{SEPARATOR_MARK}|\z))/i
        end

        # @param relative [String] the +relative_time+ alternatives
        # @return [Regexp] the leading noise of a headline: separators, and a phrase with its amount set off by a
        #   separator (+5 minutes ago: Headline+); a headline running on (+5 years ago I left+) is text
        def self.headline_noise(relative)
          /\A(?:[[:space:]]|#{SEPARATOR_MARK}|(?:#{relative})[[:space:]]*#{SEPARATOR_MARK}[[:space:]]*)+/i
        end
      end
    end
  end
end
