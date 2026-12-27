# frozen_string_literal: true

require 'cgi/escape'
require 'json'
require 'strscan'

module Html2rss
  module Html
    ##
    # Parses the text of a JSON-LD +<script>+, repairing the sloppy JSON real pages ship. The owner of the repair
    # ladder: {Channel::JsonLd} and {AutoSource::Scraper::Schema} both parse through {.parse}.
    #
    # Valid JSON is parsed as-is and never altered. Only on a +JSON::ParserError+ do the repairs run: all of them,
    # in this order, then one parse of the result:
    #
    # 1. raw control characters inside strings are escaped;
    # 2. framing lines (+<!--+, +-->+, +//+ comments, CDATA wrappers) and trailing commas are dropped;
    # 3. invalid escapes are fixed (+\'+ becomes +'+; a run of +\xNN+ is read as bytes, UTF-8 when valid, else
    #    Latin-1 per byte);
    # 4. when that still fails, the text is cut into concatenated top-level values (two JSON objects back to back),
    #    each is parsed, those that fail are dropped, and the rest are returned as an Array.
    #
    # When nothing parses and the text holds HTML entities, it is HTML-unescaped (+&quot;+) and the repairs run once
    # more; without entities the original error is raised at once.
    #
    # Every rung is a single left-to-right pass over the text (no backtracking over page text), so a hostile
    # script costs time linear in its size.
    #
    # Ported in spirit from extruct's invalid-JSON-LD handling (BSD-3-Clause, https://github.com/scrapinghub/extruct):
    # control characters, comment/CDATA framing, trailing commas, concatenated objects and HTML-escaped payloads.
    module JsonLdParser # rubocop:disable Metrics/ModuleLength -- the whole ladder has one owner
      # Lines that only frame the payload, compared after stripping.
      FRAMING_LINES = ['<!--', '-->', '<![CDATA[', ']]>', '/*<![CDATA[*/', '/*]]>*/', '//<![CDATA[', '//]]>'].freeze

      # A run of string content: plain text, or one escape pair (a backslash and one character).
      STRING_UNIT = /[^"\\]+|\\./m
      # A run of +\xNN+ escapes, or any other escape pair.
      ESCAPE_PAIR = /(?:\\x\h\h)+|\\./m
      # A comma directly before a closing bracket (whitespace between is kept).
      TRAILING_COMMA = /,(\s*[}\]])/
      # Characters JSON forbids unescaped inside strings.
      CONTROL = /[\u0000-\u001f]/

      class << self
        ##
        # @param text [String] the raw text of one +application/ld+json+ script
        # @param symbolize_names [Boolean] passed to +JSON.parse+
        # @return [Object] the parsed value; an Array when concatenated values were found
        # @raise [JSON::ParserError] when no rung produces JSON
        def parse(text, symbolize_names: false)
          JSON.parse(text, symbolize_names:)
        rescue JSON::ParserError => error
          begin
            repaired(text, symbolize_names)
          rescue JSON::ParserError
            unescaped = CGI.unescapeHTML(text)
            raise error if unescaped == text

            repaired(unescaped, symbolize_names)
          end
        end

        private

        # @raise [JSON::ParserError] when neither the repaired text nor any of its concatenated values parse
        def repaired(text, symbolize_names)
          fixed = fix_escapes(strip_framing(escape_controls(text)))
          begin
            JSON.parse(fixed, symbolize_names:)
          rescue JSON::ParserError
            concatenated(fixed, symbolize_names)
          end
        end

        # @return [Array] the one parsed value, or nothing when the chunk is not JSON (a +null+ chunk still counts)
        def parse_chunk(chunk, symbolize_names)
          [JSON.parse(chunk, symbolize_names:)]
        rescue JSON::ParserError
          []
        end

        # Splits text into [true, string body] and [false, text between strings] pieces; an unterminated string runs
        # to the end.
        def pieces(text)
          scanner = StringScanner.new(text)
          out = []
          out << (scanner.skip(/"/) ? [true, string_body(scanner)] : [false, scanner.scan(/[^"]+/)]) until scanner.eos?
          out
        end

        def string_body(scanner)
          body = +''
          body << (scanner.scan(STRING_UNIT) || scanner.getch) until scanner.eos? || scanner.peek(1) == '"'
          scanner.skip(/"/)
          body
        end

        # Rebuilds the text, mapping string bodies and the text between them through the given procs.
        def rebuild(text, strings: :itself.to_proc, others: :itself.to_proc)
          pieces(text).map { |string, chunk| string ? %("#{strings.call(chunk)}") : others.call(chunk) }.join
        end

        def escape_controls(text)
          rebuild(text, strings: ->(body) { body.gsub(CONTROL) { |char| format('\\u%04x', char.ord) } })
        end

        def fix_escapes(text)
          rebuild(text, strings: ->(body) { body.gsub(ESCAPE_PAIR) { |pair| fixed_escape(pair) } })
        end

        def fixed_escape(pair)
          return "'" if pair == "\\'"
          return pair unless pair.start_with?('\\x')

          JSON.generate(decoded_bytes(pair.scan(/\h\h/).map(&:hex)))[1..-2]
        end

        # UTF-8 when the bytes form valid UTF-8, else each byte as a Latin-1 character (JSON.generate transcodes it).
        def decoded_bytes(bytes)
          utf8 = bytes.pack('C*').force_encoding(Encoding::UTF_8)
          utf8.valid_encoding? ? utf8 : bytes.pack('C*').force_encoding(Encoding::ISO_8859_1)
        end

        def strip_framing(text)
          lines = text.lines.reject { |line| framing?(line.strip) }.join.strip
          lines = lines.delete_prefix('<!--').delete_prefix('<![CDATA[').delete_suffix('-->').delete_suffix(']]>')
          rebuild(lines, others: ->(chunk) { chunk.gsub(TRAILING_COMMA, '\\1') })
        end

        def framing?(line) = line.start_with?('//') || FRAMING_LINES.include?(line)

        # @raise [JSON::ParserError] when no chunk parses
        def concatenated(text, symbolize_names)
          values = split_values(text).flat_map { |chunk| parse_chunk(chunk, symbolize_names) }
          raise JSON::ParserError, 'no JSON value found' if values.empty?

          values.flatten(1)
        end

        # Cuts the text at each point where bracket depth returns to zero outside strings.
        def split_values(text)
          [0, *cut_points(text), text.bytesize].each_cons(2).map do |from, to|
            text.byteslice(from, to - from).sub(/\A[\s,]+/, '')
          end
        end

        # Byte offsets (+StringScanner#pos+ is O(1), +charpos+ is O(n)).
        def cut_points(text)
          scanner = StringScanner.new(text)
          depth = 0
          cuts = []
          until scanner.eos?
            before = depth
            depth = step(scanner, depth)
            cuts << scanner.pos if before.positive? && depth.zero?
          end
          cuts
        end

        def step(scanner, depth)
          if scanner.skip(/"/)
            string_body(scanner)
            depth
          else
            bracket_depth(scanner.getch, depth)
          end
        end

        def bracket_depth(char, depth)
          case char
          when '{', '[' then depth + 1
          when '}', ']' then [depth - 1, 0].max
          else depth
          end
        end
      end
    end
  end
end
