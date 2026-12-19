# frozen_string_literal: true

require 'strscan'

module Html2rss
  ##
  # A MIME type as the WHATWG MIME Sniffing Standard parses it (https://mimesniff.spec.whatwg.org/#parsing-a-mime-type):
  # the one owner of Content-Type, +<link type>+ and +<script type>+ values. Type, subtype and parameter names are
  # lowercased; the first of a repeated parameter wins; a parameter with an invalid name or value is dropped.
  # Vendored web-platform-tests data (+spec/fixtures/wpt/mimesniff/+) pins the behavior.
  #
  # {Sniffer} decides what a response body is when its MIME type is missing or generic.
  class MimeType
    # An HTTP token: the type, subtype and parameter names.
    TOKEN = /\A[!#$%&'*+\-.^_`|~0-9A-Za-z]+\z/
    # The code points a parameter value may hold: tab, space to tilde, and the high Latin-1 range.
    VALUE = /\A[\t\u0020-\u007E\u0080-\u00FF]*\z/
    # Tab, line feed, carriage return and space.
    HTTP_WHITESPACE = /[\t\n\r ]+/
    # The bytes of {HTTP_WHITESPACE}.
    HTTP_WHITESPACE_BYTES = [0x09, 0x0A, 0x0D, 0x20].freeze
    private_constant :TOKEN, :VALUE, :HTTP_WHITESPACE, :HTTP_WHITESPACE_BYTES

    class << self
      ##
      # @param value [String, #to_s, nil] a Content-Type header or a +type+ attribute
      # @return [MimeType, nil] the parsed type; nil when the value is not a MIME type
      def parse(value)
        scanner = StringScanner.new(trim_end(wire(value)).sub(/\A[\t\n\r ]+/, ''))
        type = scanner.scan(%r{[^/]*})
        return unless scanner.skip(%r{/}) && type.match?(TOKEN)

        subtype = trim_end(scanner.scan(/[^;]*/))
        return unless subtype.match?(TOKEN)

        new(type.downcase, subtype.downcase, read_parameters(scanner))
      end

      ##
      # @param value [String, #to_s, nil] a Content-Type header or a +type+ attribute
      # @return [String, nil] the +type/subtype+ in lowercase; nil when the value is not a MIME type
      def essence(value) = parse(value)&.essence

      private

      # Drops trailing HTTP whitespace by walking back from the end: linear however much whitespace there is.
      def trim_end(string)
        last = string.bytesize
        last -= 1 while last.positive? && HTTP_WHITESPACE_BYTES.include?(string.getbyte(last - 1))
        string.byteslice(0, last)
      end

      # Header values are Latin-1 bytes; a string that is already valid UTF-8 keeps its characters.
      def wire(value)
        string = value.to_s
        return string if string.encoding == Encoding::UTF_8 && string.valid_encoding?

        string.dup.force_encoding(Encoding::ISO_8859_1).encode(Encoding::UTF_8)
      end

      def read_parameters(scanner)
        parameters = {}
        until scanner.eos?
          name, value = read_parameter(scanner)
          parameters[name] = value if name && !parameters.key?(name)
        end
        parameters.freeze
      end

      # @return [Array(String, String), nil] a valid name and value; nil when the parameter is dropped
      def read_parameter(scanner)
        scanner.skip(/;/)
        scanner.skip(HTTP_WHITESPACE)
        name = scanner.scan(/[^;=]*/).downcase
        return unless scanner.skip(/=/) && !scanner.eos?

        value = scanner.peek(1) == '"' ? quoted_value(scanner) : plain_value(scanner)
        [name, value] if value && name.match?(TOKEN) && value.match?(VALUE)
      end

      # @return [String, nil] the value up to the next semicolon, without trailing whitespace; nil when empty
      def plain_value(scanner)
        value = trim_end(scanner.scan(/[^;]*/))
        value unless value.empty?
      end

      # @return [String] the contents of a quoted string (backslash escapes the next character); whatever follows
      #   it up to the next semicolon is discarded
      def quoted_value(scanner)
        scanner.skip(/"/)
        value = +''
        until scanner.eos?
          value << scanner.scan(/[^"\\]*/)
          break if scanner.eos? || scanner.getch == '"'

          value << (scanner.getch || '\\')
        end
        scanner.skip(/[^;]*/)
        value
      end
    end

    # @return [String] the lowercase type, e.g. +text+
    attr_reader :type

    # @return [String] the lowercase subtype, e.g. +html+
    attr_reader :subtype

    # @return [Hash{String => String}] the parameters by lowercase name
    attr_reader :parameters

    # @param type [String]
    # @param subtype [String]
    # @param parameters [Hash{String => String}]
    def initialize(type, subtype, parameters)
      @type = type
      @subtype = subtype
      @parameters = parameters
      @essence = "#{type}/#{subtype}".freeze
    end

    # @return [String] +type/subtype+ in lowercase
    attr_reader :essence

    # @param name [String] lowercase parameter name
    # @return [String, nil] the parameter's value
    def parameter(name) = parameters[name]

    # @return [Boolean] whether the essence is +text/html+ or +application/xhtml+xml+ (both read by the HTML parser)
    def html? = ['text/html', 'application/xhtml+xml'].include?(essence)

    # @return [Boolean] whether this is an XML MIME type (+text/xml+, +application/xml+ or +*+xml+)
    def xml? = %w[text/xml application/xml].include?(essence) || subtype.end_with?('+xml')

    # @return [Boolean] whether this is a JSON MIME type (+application/json+, +text/json+ or +*+json+)
    def json? = %w[application/json text/json].include?(essence) || subtype.end_with?('+json')

    # @param other [MimeType, Object]
    # @return [Boolean] whether both serialize alike
    def ==(other) = other.is_a?(MimeType) && to_s == other.to_s
    alias eql? ==

    # @return [Integer]
    def hash = to_s.hash

    # @return [String] the serialization of the MIME type, quoting parameter values that are not tokens
    def to_s
      parameters.reduce(essence.dup) do |string, (name, value)|
        quoted = value.match?(TOKEN) ? value : %("#{value.gsub(/["\\]/) { |char| "\\#{char}" }}")
        "#{string};#{name}=#{quoted}"
      end
    end
  end
end
