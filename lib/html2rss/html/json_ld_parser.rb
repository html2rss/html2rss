# frozen_string_literal: true

require 'cgi'
require 'json'
require 'strscan'

module Html2rss
  module Html
    ##
    # Parses the text of a JSON-LD +<script>+, repairing the sloppy JSON real pages ship. The owner of the repair
    # ladder: {Channel::JsonLd} and {AutoSource::Scraper::Schema} both parse through {.parse}.
    #
    # Valid JSON is parsed as-is and never altered. Only on a +JSON::ParserError+ do the rungs run, each on top of
    # the previous one, with a parse attempt after each:
    #
    # 1. raw control characters inside strings are escaped;
    # 2. framing lines (+<!--+, +-->+, +//+ comments, CDATA wrappers) and trailing commas are dropped;
    # 3. invalid escapes are fixed (+\'+ becomes +'+, +\xNN+ becomes +\u00NN+);
    # 4. concatenated top-level values (+{...}{...}+) are parsed one by one and returned as an Array.
    #
    # When every rung fails, the text is HTML-unescaped (+&quot;+) and the rungs run once more.
    #
    # Every rung is a single left-to-right pass over the text (no backtracking over page text), so a hostile
    # script costs time linear in its size.
    #
    # Ported in spirit from extruct's invalid-JSON-LD handling (BSD-3-Clause, https://github.com/scrapinghub/extruct):
    # control characters, comment/CDATA framing, trailing commas, concatenated objects and HTML-escaped payloads.
    module JsonLdParser
      # Lines that only frame the payload, compared after stripping.
      FRAMING_LINES = ['<!--', '-->', '<![CDATA[', ']]>', '/*<![CDATA[*/', '/*]]>*/', '//<![CDATA[', '//]]>'].freeze

      # Unescaped text up to the next quote or backslash.
      PLAIN = /[^"\\]+/
      # An escape pair (a backslash and one character).
      ESCAPE_PAIR = /\\(x\h\h|.)/m
      # A comma directly before a closing bracket (whitespace between is kept).
      TRAILING_COMMA = /,(\s*[}\]])/
      # Characters JSON forbids unescaped inside strings.
      CONTROL = /[\u0000-\u001f]/

      class << self
        ##
        # @param text [String] the script's text
        # @param symbolize_names [Boolean] passed to +JSON.parse+
        # @return [Object] the parsed value; an Array when concatenated values were found
        # @raise [JSON::ParserError] when no rung produces JSON
        def parse(text, symbolize_names: false)
          JSON.parse(text, symbolize_names:)
        rescue JSON::ParserError => error
          repaired(text, symbolize_names) || repaired(CGI.unescapeHTML(text), symbolize_names) || raise(error)
        end

        private

        # The rungs compose (each only touches what the previous left broken), so one parse after all of them is
        # the same result as a parse after each.
        def repaired(text, symbolize_names)
          fixed = fix_escapes(strip_framing(escape_controls(text)))
          attempt(fixed, symbolize_names) || concatenated(fixed, symbolize_names)
        end

        def attempt(text, symbolize_names)
          JSON.parse(text, symbolize_names:)
        rescue JSON::ParserError
          nil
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
          until scanner.eos? || scanner.peek(1) == '"'
            body << (scanner.scan(PLAIN) || scanner.scan(/\\./m) || scanner.getch)
          end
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
          rebuild(text, strings: ->(body) { body.gsub(ESCAPE_PAIR) { fixed_escape(Regexp.last_match) } })
        end

        def fixed_escape(match)
          body = match[1]
          return "\\u00#{body[1..]}" if body.length == 3

          body == "'" ? body : match[0]
        end

        def strip_framing(text)
          lines = text.lines.reject { |line| framing?(line.strip) }.join.strip
          lines = lines.delete_prefix('<!--').delete_prefix('<![CDATA[').delete_suffix('-->').delete_suffix(']]>')
          rebuild(lines, others: ->(chunk) { chunk.gsub(TRAILING_COMMA, '\\1') })
        end

        def framing?(line) = line.start_with?('//') || FRAMING_LINES.include?(line)

        def concatenated(text, symbolize_names)
          values = split_values(text).filter_map { |chunk| attempt(chunk, symbolize_names) }
          values.flat_map { |value| value.is_a?(Array) ? value : [value] } if values.size > 1
        end

        # Cuts the text at each point where bracket depth returns to zero outside strings.
        def split_values(text)
          [0, *cut_points(text), text.size].each_cons(2).map { |from, to| text[from...to].sub(/\A[\s,]+/, '').strip }
                                           .reject(&:empty?)
        end

        def cut_points(text)
          scanner = StringScanner.new(text)
          depth = 0
          cuts = []
          until scanner.eos?
            before = depth
            depth = step(scanner, depth)
            cuts << scanner.charpos if before.positive? && depth.zero?
          end
          cuts
        end

        def step(scanner, depth)
          return depth.tap { string_body(scanner) } if scanner.skip(/"/)

          case scanner.getch
          when '{', '[' then depth + 1
          when '}', ']' then [depth - 1, 0].max
          else depth
          end
        end
      end
    end
  end
end
