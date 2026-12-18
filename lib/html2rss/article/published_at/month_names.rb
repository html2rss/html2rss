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
          'January' => %w[januar janvier enero gennaio januari janeiro januarie stycznia styczeń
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

        # A word with its optional trailing dot, bounded by non-letters on both sides.
        WORD = /\p{L}+\.?/
        # A day, a word and a year: "3 set 2026".
        BARE_DAY_WORD_YEAR = /(?<=\d |\d\. )\p{L}+(?= \d{4}(?!\d))/
        # Spanish and Portuguese "de" between a day, month and year ("15 de octubre de 2026").
        DE_BEFORE_WORD = /(?<=\d) de (?=\p{L})/
        DE_BEFORE_YEAR = /(?<=\p{L}) de (?=\d)/

        class << self
          ##
          # @param string [String] date text in any supported language
          # @return [String] +string+ with each foreign month word replaced by its English name and the
          #   "de" joining day, month and year dropped; the same string when no month word is foreign
          def translate(string)
            return string unless string.match?(/\p{L}/)

            string.gsub(WORD) { |word| lookup(word) || word }
                  .gsub(BARE_DAY_WORD_YEAR) { |word| dot_only(word) || word }
                  .gsub(DE_BEFORE_WORD, ' ')
                  .gsub(DE_BEFORE_YEAR, ' ')
          end

          private

          def dot_only(word)
            bare = word.downcase
            LOOKUP["#{bare}."] if DOT_ONLY.include?(bare)
          end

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
