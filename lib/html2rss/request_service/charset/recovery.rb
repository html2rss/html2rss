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
        # Labels tried after the declared and meta labels.
        GUESSES = %w[utf-8 windows-1252 shift_jis euc-jp gbk big5].freeze
        UNGUESSABLE = %w[ISO-2022-JP UTF-16BE UTF-16LE].freeze
        # U+FFFD and half-width katakana are what a wrong Japanese decode produces.
        MESS = /[\uFFFD\uFF61-\uFF9F]/
        # CJK between ASCII letters ("Dobru歬a") is what Latin text decoded as a CJK encoding looks like.
        SANDWICH = /[A-Za-z][\p{Han}\p{Hiragana}\p{Katakana}]{1,2}(?=[A-Za-z])/
        NON_ASCII_RUN = /[^\x00-\x7F]{2,}/
        private_constant :MIN_REPLACEMENTS, :MIN_CHARS, :SOUND, :DECENT, :SHARE, :LEGACY_SHARE, :PROBE_BYTES, :GUESSES,
                         :UNGUESSABLE, :MESS, :SANDWICH, :NON_ASCII_RUN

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
        # @param bytes [String] the body
        # @param label [String] the declared label (normalized)
        # @yieldparam candidate [String] a label
        # @yieldparam sample [String] the head of the body
        # @yieldreturn [String] the sample decoded under that label
        # @return [String] the candidate whose decode has the least mess; it must score at most half the declared
        #   label's mess to replace it, else the declared label
        def self.best_label(bytes, label)
          sample = bytes.byteslice(0, PROBE_BYTES).b
          scored = candidates(sample, label).to_h do |candidate|
            text = yield(candidate, sample)
            [candidate, [mess(text, candidate), text.size]]
          end
          best, (best_mess, chars) = scored.min_by { _2.first }
          best_mess * 2 <= scored.fetch(label).first && best_mess * DECENT <= chars ? best : label
        end

        # @param sample [String] the head of the body, binary
        # @param label [String] the declared label
        # @return [Array<String>] the declared label first, then the meta label and guesses, one per encoding
        # @param [Object] label
        def self.candidates(sample, label)
          others = [MetaPrescan.call(sample), *GUESSES].select { |candidate| guessable?(Labels[candidate]) }
          [label, *others].uniq { |candidate| Labels[candidate] }
        end

        # windows-1252 accepts any byte, so runs of non-ASCII characters count against it too.
        def self.mess(text, label)
          runs = Labels[label] == 'windows-1252' ? text.scan(NON_ASCII_RUN).sum(&:size) : 0
          text.scan(MESS).size + text.scan(SANDWICH).size + runs
        end
        private_class_method :candidates, :mess
      end
    end
  end
end
