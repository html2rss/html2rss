# frozen_string_literal: true

module Html2rss
  module Html
    ##
    # Parser for the +srcset+ attribute, following the WHATWG HTML "parse a srcset attribute" algorithm: candidates
    # are separated by commas outside a URL (a URL is the whitespace-delimited token, so commas inside it stay),
    # each carries at most one width (+480w+) or pixel density (+2x+) descriptor, and no descriptor means +1x+.
    # A candidate with an invalid descriptor combination is dropped alone. Nothing is fetched.
    #
    # Test cases are adapted from the srcset tests of the lychee link checker (MIT OR Apache-2.0).
    module Srcset
      # ASCII whitespace of the HTML spec: space, tab, LF, FF, CR.
      WHITESPACE = [32, 9, 10, 12, 13].freeze
      # Longest srcset attribute parsed; a longer one yields no candidates (it bounds every later scan).
      MAX_CHARS = 4_096
      # ASCII `,`.
      COMMA = 44
      # ASCII `(`.
      OPEN_PAREN = 40
      # ASCII `)`.
      CLOSE_PAREN = 41

      Candidate = Data.define(:url, :descriptor, :width, :density)

      ##
      # One image candidate.
      #
      # @!attribute [r] url
      #   @return [String] the candidate URL, unresolved
      # @!attribute [r] descriptor
      #   @return [String] the accepted descriptors as written (+"480w"+, +"2x"+, +"100w 50h"+), empty for none
      # @!attribute [r] width
      #   @return [Integer, nil] the width descriptor
      # @!attribute [r] density
      #   @return [Float] the pixel density descriptor; +1.0+ without a width or density descriptor
      class Candidate
        # @return [Array<Numeric>] sort key: any width outranks any density, then the larger value
        def rank = width ? [1, width] : [0, density]
      end

      # Descriptor unit => the field it sets.
      UNIT_FIELDS = { 'w' => :width, 'x' => :density, 'h' => :height }.freeze
      # Descriptor unit => fields that may not be set already (each unit once; +w+ and +x+ exclude each other,
      # +x+ also excludes +h+).
      UNIT_CONFLICTS = { 'w' => %i[width density], 'x' => %i[width density height], 'h' => %i[height density] }.freeze

      class << self
        ##
        # @param string [String, nil] raw srcset attribute value; one over {MAX_CHARS} bytes yields nothing
        # @return [Array<Candidate>] the valid candidates in source order
        def parse(string)
          string = string.to_s
          return [] if string.bytesize > MAX_CHARS

          candidates = []
          index = 0
          while index < string.bytesize
            index = skip(string, index) { sep?(_1) }
            break if index >= string.bytesize

            index = read_candidate(string, index, candidates)
          end
          candidates
        end

        ##
        # @param candidates [Array<Candidate>]
        # @return [Candidate, nil] the widest candidate, else the densest; of equal ones, the later
        def best(candidates) = candidates.each_with_index.max_by { |candidate, index| [candidate.rank, index] }&.first

        private

        # Reads one candidate starting at +index+, appends it when valid, and returns the index after it.
        def read_candidate(string, index, candidates)
          url_end = skip(string, index) { !ws?(_1) }
          url = string.byteslice(index, url_end - index)
          # A URL ending in commas has no descriptors: the commas end the candidate.
          return candidate_without_descriptors(string, index, url_end, candidates) if url.end_with?(',')

          stop = descriptors_end(string, url_end)
          tokens = string.byteslice(url_end, stop - url_end).split(/[ \t\n\f\r]+/).reject(&:empty?)
          candidate = build(url, tokens)
          candidates << candidate if candidate
          stop + 1
        end

        # One scan back over the trailing commas of the URL token at +start...stop+.
        def candidate_without_descriptors(string, start, stop, candidates)
          last = stop
          last -= 1 while string.getbyte(last - 1) == COMMA
          candidates << build(string.byteslice(start, last - start), [])
          stop
        end

        # Index of the comma that ends the descriptors starting at +index+ (one inside parentheses does not), or
        # the end of +string+.
        def descriptors_end(string, index)
          depth = 0
          while index < string.bytesize
            byte = string.getbyte(index)
            break if byte == COMMA && depth.zero?

            depth += 1 if byte == OPEN_PAREN
            depth -= 1 if byte == CLOSE_PAREN && depth.positive?
            index += 1
          end
          index
        end

        # @return [Candidate, nil] nil when the descriptors are invalid
        def build(url, tokens)
          found = {}
          return unless tokens.all? { accept?(found, _1) } && (found[:width] || !found.key?(:height))

          Candidate.new(url:, descriptor: tokens.join(' '), width: found[:width], density: found[:density] || 1.0)
        end

        # Records one descriptor in +found+; false when it is invalid or conflicts with an earlier one.
        def accept?(found, token)
          unit = token[-1]
          return false unless UNIT_FIELDS.key?(unit) && free?(found, *UNIT_CONFLICTS.fetch(unit))

          value = unit == 'x' ? density(token.chop) : integer(token.chop)
          found[UNIT_FIELDS.fetch(unit)] = value if value
        end

        def free?(found, *keys) = keys.none? { found.key?(_1) }

        def integer(value) = (value.to_i if digits?(value) && value.to_i.positive?)

        # A non-negative floating-point number: digits, an optional fraction (digits after the dot) and an
        # optional exponent.
        def density(value)
          mantissa, exponent, extra = value.downcase.split('e', 3)
          valid = !extra && !mantissa.to_s.empty? && decimal?(mantissa) && (exponent.nil? || exponent?(exponent))
          value.to_f if valid
        end

        def exponent?(text) = digits?(text.delete_prefix('+').delete_prefix('-'))

        def decimal?(mantissa)
          whole, fraction, more = mantissa.split('.', -1)
          return false if more

          fraction.nil? ? digits?(whole) : (whole.empty? || digits?(whole)) && digits?(fraction)
        end

        def digits?(value) = !value.empty? && value.bytes.all? { _1.between?(48, 57) }

        # Index of the first byte at or after +index+ that fails the block, or the end of +string+.
        def skip(string, index)
          index += 1 while index < string.bytesize && yield(string.getbyte(index))
          index
        end

        def sep?(byte) = ws?(byte) || byte == COMMA

        def ws?(byte) = WHITESPACE.include?(byte)
      end
    end
  end
end
