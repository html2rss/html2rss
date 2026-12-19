# frozen_string_literal: true

module Html2rss
  class Article
    module PublishedAt
      ##
      # Owner of non-English month names. +Date._parse+ knows only the English three-letter prefixes, and an
      # unknown month word turns the day into a seconds field ("30. Oktober 2026" reads as today at 00:00:30).
      # {.translate} rewrites whole month words of de, fr, es, it, nl, pt, sv, da and pl (full names, pl genitive,
      # common abbreviations) to English before parsing; English text passes unchanged. The table is hand-written
      # (CLDR format and stand-alone names) and every spelling maps to one month in every language, so the lookup
      # needs no language hint.
      module MonthNames
        # English month name => spellings of the other languages, downcased.
        TABLE = {
          'January' => %w[januar jänner janvier enero gennaio januari janeiro januarie stycznia styczeń
                          janv. ene. gen. jän. sty.],
          'February' => %w[februar février fevrier febrero febbraio februari fevereiro lutego luty févr. fevr.
                           fév. lut.],
          'March' => %w[märz marz mars marzo maart março marts marca marzec mär. mrt.],
          'April' => %w[avril abril aprile kwietnia kwiecień avr. abr. kwi.],
          'May' => %w[mai mayo maggio mei maio maj maja],
          'June' => %w[juni juin junio giugno junho czerwca czerwiec giu. cze.],
          'July' => %w[juli juillet julio luglio julho lipca lipiec juil. lug. lip.],
          'August' => %w[august août aout agosto augustus sierpnia sierpień ago. sie.],
          'September' => %w[septembre septiembre setembro setembre settembre september września wrzesień
                            sept. set. setiembre wrz.],
          'October' => %w[oktober octobre octubre ottobre outubro października październik okt. ott. out. paź.],
          'November' => %w[novembre noviembre listopada listopad lis.],
          'December' => %w[dezember dezembro décembre decembre diciembre dicembre desember grudnia grudzień
                           déc. dic. dez. des. gru.]
        }.freeze

        # Spelling => English month name. A spelling under two months would shrink the table: the spec compares sizes.
        LOOKUP = TABLE.each_with_object({}) do |(english, names), lookup|
          names.each do |name|
            lookup[name] = english
          end
        end.freeze

        # Abbreviations that are everyday words ("set", "out", "sie", "des", "ago"): a month with their dot, or
        # bare only between a day and a four-digit year ({BARE_DAY_WORD_YEAR}).
        DOT_ONLY = %w[set out sie des ago gen lis lip sty gru lut].freeze

        # Any word {.translate} may rewrite or drop, as a cheap test before it allocates: text without one (English,
        # numbers, "2 days ago") is returned as is.
        # Words {.translate} may rewrite or drop: every {LOOKUP} spelling without its dot, plus "de" and "1er".
        CANDIDATE_WORDS = ((LOOKUP.keys.map { _1.delete_suffix('.') } + %w[de 1er]).uniq - DOT_ONLY).freeze
        # A cheap test before {.translate} allocates: text without a candidate word, a dotted or day-and-year
        # {DOT_ONLY} abbreviation (English, numbers, "2 days ago") is returned as is.
        CANDIDATE = /
          (?<!\p{L})(?:#{Regexp.union(CANDIDATE_WORDS).source})(?!\p{L})
          |(?<!\p{L})(?:#{Regexp.union(DOT_ONLY).source})\.
          |(?<=\d\ |\d\.\ )(?:#{Regexp.union(DOT_ONLY).source})(?=\ \d{4})
        /xi
        # A word with its optional trailing dot, bounded by non-letters on both sides.
        WORD = /\p{L}+\.?/
        # A day, a word and a year: "3 set 2026".
        BARE_DAY_WORD_YEAR = /(?<=\d |\d\. )\p{L}+(?= \d{4}(?!\d))/
        # Month numbers; +Date._parse+ can read the digits of an unknown month word's text as a bogus month (20).
        MONTHS = (1..12)
        # A numeric day-month-year date ("10/30/2026", "30.10.26"): it holds the month, whatever word stands beside it.
        NUMERIC_DATE = %r{\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4}}
        # The French ordinal first day: "1er janvier".
        FRENCH_FIRST = /(?<!\d)1er(?!\p{L})/
        # Spanish and Portuguese "de" between a day and a month ("15 de octubre").
        DE_BEFORE_WORD = /(?<=\d) de (?=\p{L})/
        # The same "de" between a month and a year ("octubre de 2026").
        DE_BEFORE_YEAR = /(?<=\p{L}) de (?=\d)/

        class << self
          ##
          # {.translate} unless the text is {.dated?}.
          # @param string [String] date text
          # @return [String] +string+ with its foreign month words in English
          def localize(string)
            string.match?(CANDIDATE) && !dated?(string, DateTime._parse(string)) ? translate(string) : string
          end

          ##
          # Whether the text holds a month and a day already, so a word beside it is no month: a numeric date
          # ("10/30/2026") or a valid month and a day in the +Date._parse+ result: "2026-10-30 Mai" is October 30.
          # @param string [String] date text
          # @param parts [Hash] +Date._parse+ of +string+
          # @return [Boolean]
          def dated?(string, parts)
            string.match?(NUMERIC_DATE) || (parts[:mday] && MONTHS.cover?(parts[:mon])) || false
          end

          ##
          # One parse for a caller that wants the localized text and its components.
          # @param string [String] date text
          # @return [Array(String, Hash)] the text with its month words in English, and its components (empty when
          #   {PublishedAt.components} rejects them)
          def reading(string)
            parts = DateTime._parse(string)
            return [string, parts] if dated?(string, parts)

            text = translate(string)
            [text, PublishedAt.components(text) || {}]
          end

          ##
          # @param string [String] date text in any supported language
          # @return [String] +string+ with each foreign month word replaced by its English name and the
          #   "de" joining day, month and year and the "er" of "1er" dropped
          def translate(string)
            return string unless string.match?(CANDIDATE)

            string.gsub(WORD) { |word| lookup(word) || word }
                  .gsub(BARE_DAY_WORD_YEAR) { |word| LOOKUP["#{word.downcase}."] || word }
                  .gsub(FRENCH_FIRST, '1')
                  .gsub(DE_BEFORE_WORD, ' ')
                  .gsub(DE_BEFORE_YEAR, ' ')
          end

          private

          # The English month of +word+ (a dot is dropped), or nil. A bare abbreviation counts unless it is in
          # {DOT_ONLY}.
          def lookup(word)
            bare = word.downcase.delete_suffix('.')
            return LOOKUP[bare] || LOOKUP["#{bare}."] if word.end_with?('.')

            LOOKUP[bare] || (LOOKUP["#{bare}."] unless DOT_ONLY.include?(bare))
          end
        end
      end
    end
  end
end
