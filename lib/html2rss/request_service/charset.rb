# frozen_string_literal: true

module Html2rss
  class RequestService
    ##
    # Decodes HTML response bytes to UTF-8 by the WHATWG rules: a byte order mark wins, then the Content-Type
    # label, then a +<meta>+ label found by {MetaPrescan}, then UTF-8. Labels resolve through {Labels}; a label
    # that is unknown is ignored. A body that is invalid for every Ruby encoding of the chosen label is decoded
    # as UTF-8 with invalid bytes replaced.
    module Charset
      # Byte order marks and the encoding each one selects; the mark itself is dropped.
      BOMS = { [0xEF, 0xBB, 0xBF] => 'utf-8', [0xFE, 0xFF] => 'utf-16be', [0xFF, 0xFE] => 'utf-16le' }
             .transform_keys { |bytes| bytes.pack('C*') }.freeze
      # Canonical encoding name => Ruby encodings tried in order. UTF-8 has none: it is the scrub fallback.
      # GBK falls back to GB18030 (a superset) and Big5 to Big5-HKSCS, so a page that decoded under the narrower
      # table before still decodes identically.
      RUBY_ENCODINGS = {
        'UTF-8' => [],
        'IBM866' => [Encoding::IBM866],
        'ISO-8859-2' => [Encoding::ISO_8859_2], 'ISO-8859-3' => [Encoding::ISO_8859_3],
        'ISO-8859-4' => [Encoding::ISO_8859_4], 'ISO-8859-5' => [Encoding::ISO_8859_5],
        'ISO-8859-6' => [Encoding::ISO_8859_6], 'ISO-8859-7' => [Encoding::ISO_8859_7],
        'ISO-8859-8' => [Encoding::ISO_8859_8], 'ISO-8859-8-I' => [Encoding::ISO_8859_8],
        'ISO-8859-10' => [Encoding::ISO_8859_10], 'ISO-8859-13' => [Encoding::ISO_8859_13],
        'ISO-8859-14' => [Encoding::ISO_8859_14], 'ISO-8859-15' => [Encoding::ISO_8859_15],
        'ISO-8859-16' => [Encoding::ISO_8859_16],
        'KOI8-R' => [Encoding::KOI8_R], 'KOI8-U' => [Encoding::KOI8_U],
        'macintosh' => [Encoding::MacRoman], 'x-mac-cyrillic' => [Encoding::MacCyrillic],
        'windows-874' => [Encoding::Windows_874],
        'windows-1250' => [Encoding::Windows_1250], 'windows-1251' => [Encoding::Windows_1251],
        'windows-1252' => [Encoding::Windows_1252], 'windows-1253' => [Encoding::Windows_1253],
        'windows-1254' => [Encoding::Windows_1254], 'windows-1255' => [Encoding::Windows_1255],
        'windows-1256' => [Encoding::Windows_1256], 'windows-1257' => [Encoding::Windows_1257],
        'GBK' => [Encoding::GBK, Encoding::GB18030], 'gb18030' => [Encoding::GB18030],
        'Big5' => [Encoding::Big5, Encoding::Big5_HKSCS],
        'EUC-JP' => [Encoding::EUC_JP], 'ISO-2022-JP' => [Encoding::ISO_2022_JP],
        'Shift_JIS' => [Encoding::Windows_31J], 'EUC-KR' => [Encoding::CP949],
        'UTF-16BE' => [Encoding::UTF_16BE], 'UTF-16LE' => [Encoding::UTF_16LE]
      }.freeze
      # Labels whose Ruby encodings differ from their encoding's: Ruby's Big5 silently drops HKSCS rows such as
      # c6a1 (①), so a page that names big5-hkscs decodes with Big5-HKSCS alone.
      LABEL_RUBY_ENCODINGS = { 'big5-hkscs' => [Encoding::Big5_HKSCS].freeze }.freeze
      # Decoded value of a non-empty body under a replacement label (hz-gb-2312, iso-2022-cn, iso-2022-kr, ...).
      REPLACEMENT = '�'

      # Fallback for the windows-* single-byte tables. Ruby leaves some bytes undefined; in the WHATWG index each one
      # below 0xA0 is the C1 control of the same value and each one above is an error, decoded per byte as U+FFFD.
      # Checked against index-windows-{874,1250..1257}.txt: Ruby's defined bytes match the index exactly.
      WINDOWS_FALLBACK = lambda do |char|
        byte = char.getbyte(0)
        byte < 0xA0 ? byte.chr(Encoding::UTF_8) : REPLACEMENT
      end
      # Encoding name => fallback for the bytes its Ruby encoding leaves undefined.
      FALLBACKS = RUBY_ENCODINGS.keys.grep(/\Awindows-/).to_h { |name| [name, WINDOWS_FALLBACK] }.freeze
      # Fallback of a lenient decode for the bytes a non-windows encoding leaves undefined.
      REPLACE = ->(_char) { REPLACEMENT }
      private_constant :REPLACE, :BOMS, :RUBY_ENCODINGS, :LABEL_RUBY_ENCODINGS, :REPLACEMENT, :WINDOWS_FALLBACK,
                       :FALLBACKS

      ##
      # @param bytes [String] the response body (any encoding; read as bytes)
      # @param transport_label [String, nil] the Content-Type charset parameter
      # @return [String] the body decoded to UTF-8, byte order mark removed
      def self.decode(bytes, transport_label = nil)
        bytes = bytes.b
        bom = BOMS.keys.find { |mark| bytes.start_with?(mark) }
        return transcode(bytes.byteslice(bom.bytesize..), BOMS.fetch(bom)) if bom

        label = Labels.normalize(transport_label)
        transcode(bytes, Labels[label] ? label : MetaPrescan.call(bytes))
      end

      ##
      # @param bytes [String] binary body without a byte order mark
      # @param label [String, nil] a normalized label, or nil for UTF-8
      # @return [String] the body decoded to UTF-8
      def self.transcode(bytes, label)
        case Labels[label]
        when 'replacement' then bytes.empty? ? '' : REPLACEMENT
        when 'windows-1258' then Windows1258.decode(bytes)
        when 'x-user-defined' then bytes.unpack('C*').map { |byte| byte < 0x80 ? byte : byte + 0xF700 }.pack('U*')
        else strict_or_scrub(bytes, label)
        end
      end

      ##
      # @param bytes [String] binary body the caller owns (its encoding tag is changed)
      # @param label [String, nil] a normalized label, or nil for UTF-8
      # @return [String] the first strict decode that succeeds, else the bytes when they are valid UTF-8, else {recover}
      def self.strict_or_scrub(bytes, label)
        name = Labels[label]
        ruby_encodings(label, name).each do |encoding|
          return bytes.force_encoding(encoding).encode(Encoding::UTF_8, fallback: FALLBACKS[name])
        rescue Encoding::UndefinedConversionError, Encoding::InvalidByteSequenceError,
               Encoding::ConverterNotFoundError
          # try the next candidate
        end
        utf8 = bytes.force_encoding(Encoding::UTF_8)
        utf8.valid_encoding? ? utf8 : recover(bytes, label || 'utf-8')
      end

      ##
      # Decodes a body no strict decode accepted: per character with U+FFFD, then {Recovery} when that leaves
      # visible mess (a candidate must also beat the declared decode on the whole body). A decode that is still
      # more than one U+FFFD in twenty characters falls back to UTF-8 scrubbed.
      # @return [String] the body decoded to UTF-8
      def self.recover(bytes, label)
        declared = lenient(bytes, label)
        best = Recovery.suspect?(declared, legacy: Recovery.legacy?(Labels[label])) ? best_label(bytes, label) : label
        unless best == label
          candidate = lenient(bytes, best)
          return candidate if Recovery.accept?(candidate, best, declared, label)
        end

        Recovery.sound?(declared) ? declared : bytes.force_encoding(Encoding::UTF_8).scrub
      end

      def self.best_label(bytes, label)
        Recovery.best_label(bytes, label) { |candidate, sample| lenient(sample, candidate) }
      end

      # @return [String] +bytes+ decoded per character, each invalid or undefined sequence as U+FFFD; UTF-8, ISO-2022
      #   and UTF-16 labels decode as UTF-8 scrubbed
      def self.lenient(bytes, label)
        name = Labels[label]
        encoding = Recovery.guessable?(name) && ruby_encodings(label, name).last
        return bytes.force_encoding(Encoding::UTF_8).scrub unless encoding

        fallback = FALLBACKS.fetch(name, REPLACE)
        bytes.force_encoding(encoding).encode(Encoding::UTF_8, invalid: :replace, replace: REPLACEMENT, fallback:)
      end

      # @return [Array<Encoding>] the Ruby encodings of a label, none for UTF-8
      def self.ruby_encodings(label, name)
        LABEL_RUBY_ENCODINGS.fetch(label) { name ? RUBY_ENCODINGS.fetch(name) : [] }
      end
      private_class_method :transcode, :strict_or_scrub, :recover, :best_label, :lenient, :ruby_encodings
    end
  end
end
