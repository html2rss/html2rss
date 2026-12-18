# frozen_string_literal: true

module Html2rss
  class RequestService
    module Charset
      ##
      # Re-checks the encoding of a body whose declared decode still leaves visible U+FFFD (a wrong or missing
      # label). Candidates are the declared label, the meta label and a few common encodings, scored on the head of
      # the body; the scoring follows charset_normalizer's mess idea (see NOTICE). Work is bounded by PROBE_BYTES
      # and the candidate count. ISO-2022 and UTF-16 are never guessed.
      module Recovery
        # A lenient decode with at least this many U+FFFD (and over the SHARE rate) is re-checked.
        MIN_REPLACEMENTS = 3
        # A decode shorter than this cannot be judged.
        MIN_CHARS = 256
        # A lenient decode with more than one U+FFFD per SOUND characters is not kept over UTF-8 scrubbed.
        # A candidate must stay under one mess per DECENT characters to replace the declared label.
        SOUND = 20
        DECENT = 100
        # Mess tolerated before a re-check, as one per this many characters: a UTF-8 decode (invalid bytes mean a
        # wrong label) is re-checked early; a legacy decode (a few vendor-extension bytes are normal) late.
        SHARE = 5000
        LEGACY_SHARE = 100
        PROBE_BYTES = 64 * 1024
        # Characters dropped from the end of a cut probe, so a split multibyte character adds no mess.
        CUT = 4
        CJK = %w[Shift_JIS EUC-JP GBK gb18030 Big5 EUC-KR].freeze
        JAPANESE = %w[Shift_JIS EUC-JP].freeze
        KANA = /[\p{Hiragana}\p{Katakana}]/
        HAN = /\p{Han}/
        # A candidate is Japanese when at least one CJK character in this many is kana.
        KANA_SHARE = 10
        HANGUL = /[\uAC00-\uD7A3]/
        HANGUL_SHARE = 5
        KATAKANA_SHARE = 10
        # Labels tried after the declared and meta labels.
        GUESSES = %w[utf-8 windows-1252 shift_jis euc-jp gbk big5].freeze
        UNGUESSABLE = %w[ISO-2022-JP UTF-16BE UTF-16LE].freeze
        # U+FFFD and half-width katakana are what a wrong Japanese decode produces.
        MESS = /[\uFFFD\uFF61-\uFF9F]/
        # CJK between ASCII letters ("Dobru歬a") is what Latin text decoded as a CJK encoding looks like.
        SANDWICH = /[A-Za-z][\p{Han}\p{Hiragana}\p{Katakana}]{1,2}(?=[A-Za-z])/
        NON_ASCII_RUN = /[^\x00-\x7F]{2,}/
        private_constant :MIN_REPLACEMENTS, :MIN_CHARS, :SOUND, :DECENT, :SHARE, :LEGACY_SHARE, :PROBE_BYTES, :CUT,
                         :CJK, :JAPANESE, :KANA, :HAN, :KANA_SHARE, :HANGUL, :HANGUL_SHARE, :KATAKANA_SHARE,
                         :GUESSES, :UNGUESSABLE, :MESS, :SANDWICH, :NON_ASCII_RUN

        # @param text [String] a lenient decode
        # @param legacy [Boolean] whether the declared encoding is a legacy one, see {SHARE}
        # @return [Boolean] whether its U+FFFD share warrants a re-check
        def self.suspect?(text, legacy:)
          count = text.count("\uFFFD")
          count >= MIN_REPLACEMENTS && text.size >= MIN_CHARS && count * (legacy ? LEGACY_SHARE : SHARE) > text.size
        end

        # @param name [String, nil] a canonical encoding name
        # @return [Boolean] whether it is decoded per character and is not UTF-8
        def self.legacy?(name) = guessable?(name) && name != 'UTF-8'

        # @param text [String] a lenient decode
        # @return [Boolean] whether at most one character in SOUND is U+FFFD
        def self.sound?(text) = text.count("\uFFFD") * SOUND <= text.size

        # @param name [String, nil] a canonical encoding name
        # @return [Boolean] whether the encoding may be decoded per character or guessed (not ISO-2022 or UTF-16)
        def self.guessable?(name) = !name.nil? && RUBY_ENCODINGS.key?(name) && !UNGUESSABLE.include?(name)

        ##
        # Scores the candidates on the head of the body (cut at a character boundary) and keeps the best one that
        # {accept?} takes over the declared label. Several plausible double-byte CJK candidates are ambiguous
        # (Big5, GBK, EUC-KR and EUC-JP Han overlap), so then it abstains unless a Japanese candidate shows kana.
        # @param bytes [String] the body
        # @param label [String] the declared label (normalized)
        # @yieldparam candidate [String] a label
        # @yieldparam sample [String] the head of the body
        # @yieldreturn [String] the sample decoded under that label
        # @return [String] the chosen label; the declared label when nothing is decisive
        def self.best_label(bytes, label, &)
          sample = bytes.byteslice(0, PROBE_BYTES).b
          passing = accepted(bytes, sample, label, &)
          korean = passing.any? { cjk_japanese?(_1.first) } && korean?(probe(yield('euc-kr', sample), bytes))
          choose(passing, korean:)&.first || label
        end

        # @return [Array<Array(String, String)>] the [label, probe text] pairs {accept?} takes over the declared one
        def self.accepted(bytes, sample, label)
          decoded = candidates(sample, label).map { |candidate| [candidate, probe(yield(candidate, sample), bytes)] }
          declared = decoded.shift.last
          decoded.select { |candidate, text| accept?(text, candidate, declared, label) }
        end

        ##
        # @param text [String] a candidate decode of the whole or the probed body
        # @param label [String] the candidate's label
        # @param declared [String] the declared decode of the same bytes
        # @param declared_label [String] the declared label
        # @return [Boolean] whether the candidate has at most half the declared decode's mess, and under one mess
        #   per DECENT characters
        def self.accept?(text, label, declared, declared_label)
          mess = mess(text, label)
          mess * 2 <= mess(declared, declared_label) && mess * DECENT <= text.size
        end

        # @param passing [Array<Array(String, String)>] accepted [label, text] pairs in candidate order
        # @return [Array(String, String), nil] the least messy; among CJK ones only a single one or a kana-heavy
        #   Japanese one
        # @param [Boolean] korean
        def self.choose(passing, korean: false)
          best = least_messy(passing)
          best && cjk?(best) ? choose_cjk(passing.select { cjk?(_1) }, korean:) : best
        end

        # @param pairs [Array<Array(String, String)>] accepted CJK [label, text] pairs
        # @param korean [Boolean] whether the same bytes also read as Korean
        # @return [Array(String, String), nil] the kana-heavy Japanese pair with the least mess, else the only pair;
        #   a Japanese pair needs katakana when the bytes also read as Korean
        def self.choose_cjk(pairs, korean:)
          japanese = pairs.select { |label, text| japanese?(label, text, korean) }
          least_messy(japanese) || (pairs.first if pairs.one? && !(korean && cjk_japanese?(pairs.first.first)))
        end

        def self.japanese?(label, text, korean)
          cjk_japanese?(label) && kana?(text) && (!korean || katakana?(text))
        end

        def self.cjk?(pair) = CJK.include?(Labels[pair.first])

        def self.cjk_japanese?(label) = JAPANESE.include?(Labels[label])

        # Row A4 is hiragana in EUC-JP and jamo in EUC-KR, so Korean chat text reads as clean Japanese. Row A5 is
        # katakana only in Japanese; when the same bytes also read as Korean, kana alone is not evidence.
        # @param text [String] the probe decoded as EUC-KR
        # @return [Boolean] whether it is clean and at least one in HANGUL_SHARE non-ASCII characters is a syllable
        def self.korean?(text)
          non_ascii = text.scan(/[^\x00-\x7F]/).size
          syllables = text.scan(HANGUL).size
          mess(text, 'euc-kr') * DECENT <= text.size && syllables.positive? && syllables * HANGUL_SHARE >= non_ascii
        end

        # @return [Boolean] whether at least one kana in KATAKANA_SHARE is katakana
        def self.katakana?(text)
          katakana = text.scan(/\p{Katakana}/).size
          katakana.positive? && katakana * KATAKANA_SHARE >= text.scan(KANA).size
        end

        # @return [Array(String, String), nil] the pair with the least mess
        def self.least_messy(pairs) = pairs.min_by { |label, text| mess(text, label) }

        # @param text [String] the probe decoded
        # @param bytes [String] the whole body
        # @return [String] the text, without its last CUT characters when the probe was cut from a longer body
        def self.probe(text, bytes) = bytes.bytesize > PROBE_BYTES ? text[0...-CUT] : text

        # @return [Boolean] whether at least one in KANA_SHARE CJK characters is kana
        def self.kana?(text)
          kana = text.scan(KANA).size
          kana.positive? && kana * KANA_SHARE >= kana + text.scan(HAN).size
        end

        # @param sample [String] the head of the body, binary
        # @param label [String] the declared label
        # @return [Array<String>] the declared label first, then the meta label and guesses, one per encoding
        def self.candidates(sample, label)
          others = [MetaPrescan.call(sample), *GUESSES].select { |candidate| guessable?(Labels[candidate]) }
          [label, *others].uniq { |candidate| Labels[candidate] }
        end

        # windows-1252 accepts any byte, so runs of non-ASCII characters count against it too.
        def self.mess(text, label)
          runs = Labels[label] == 'windows-1252' ? text.scan(NON_ASCII_RUN).sum(&:size) : 0
          text.scan(MESS).size + text.scan(SANDWICH).size + runs
        end
        private_class_method :candidates, :mess, :choose, :kana?, :least_messy, :probe, :choose_cjk, :cjk?,
                             :cjk_japanese?, :japanese?, :accepted, :korean?, :katakana?
      end
    end
  end
end
