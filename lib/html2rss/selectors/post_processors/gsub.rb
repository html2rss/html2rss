# frozen_string_literal: true

require 'regexp_parser'

module Html2rss
  class Selectors
    module PostProcessors
      ##
      # Imagine this HTML:
      #    <h1>Foo bar and boo<h1>
      #
      # YAML usage example:
      #    selectors:
      #      title:
      #        selector: h1
      #        post_process:
      #          name: gsub
      #          pattern: boo
      #          replacement: baz
      #
      # Would return:
      #    'Foo bar and baz'
      #
      # `pattern` is a String parsed as a Regexp. A slash-wrapped pattern
      # (`/boo/`) has the slashes removed. Trailing flags after the closing
      # slash are Ruby Regexp options: `i` (ignore case), `m` (dot matches
      # newline), `x` (extended), in any combination such as `/boo/im`.
      # Any other trailing ASCII letters (`/boo/g`) are rejected; wrap such text in
      # slashes (`//news/de/`) to match it literally.
      #
      # `replacement` can be a String or a Hash.
      #
      # See the doc on [String#gsub](https://ruby-doc.org/core/String.html#method-i-gsub) for more info.
      class Gsub < Base
        # Expected Ruby class for the extracted value before this post-processor runs.
        VALUE_TYPE = String

        # Character cap for the authored +pattern+ string (before slash stripping).
        # Same unit as JSON Schema +maxLength+.
        MAX_PATTERN_LENGTH = 256

        # Ruby Regexp options accepted as trailing flags on a slash-wrapped pattern.
        FLAG_OPTIONS = { 'i' => Regexp::IGNORECASE, 'm' => Regexp::MULTILINE, 'x' => Regexp::EXTENDED }.freeze

        # Config-facing options contract (validator / SchemaExport / Base.validate_options!).
        OPTIONS = [
          OptionSpec.new(name: :pattern, type: String, max_length: MAX_PATTERN_LENGTH),
          OptionSpec.new(name: :replacement, type: [String, Hash])
        ].freeze

        # JSON Schema description, exported by {SchemaExport}.
        DESCRIPTION = format(
          'Replace matches of `pattern` in the extracted string with `replacement` ' \
          '(Ruby String#gsub; pattern may be a regexp-like string such as `/boo/` or `/boo/im`; ' \
          'trailing flags other than i, m, x are rejected). ' \
          'Patterns over %d characters as written, or with nested quantifiers, are rejected.',
          MAX_PATTERN_LENGTH
        ).freeze

        # Example post-process objects for JSON Schema +examples+.
        EXAMPLES = [
          { 'name' => 'gsub', 'pattern' => 'boo', 'replacement' => 'baz' }
        ].freeze

        ##
        # Compiles and memoizes a gsub +pattern+ string as a Regexp.
        #
        # Raises before memoizing when the authored pattern exceeds
        # {MAX_PATTERN_LENGTH} characters, its star-height is greater than 1, or it does not parse.
        #
        # @param string [String]
        # @return [Regexp]
        # @raise [InvalidOption] when +string+ is not a String, exceeds the character cap,
        #   contains nested quantifiers, or does not parse
        def self.compiled_pattern(string)
          compiled_patterns[string] ||= compile_regexp_string(string)
        end

        # rubocop:disable-next ThreadSafety/ClassInstanceVariable
        def self.compiled_patterns
          @compiled_patterns ||= {}
        end
        private_class_method :compiled_patterns

        # Parses the given String and builds a Regexp out of it.
        #
        # Length is the character count of the authored string (the JSON Schema
        # +maxLength+ unit). {regexp_source_and_flags} then splits off the source
        # and any trailing flags, {regexp_options} maps the flags to Regexp options,
        # the source is parsed with those options and walked for nested quantifiers,
        # and +Regexp.new(source, options)+ builds the result. Parser errors are
        # re-raised as InvalidOption so validation and execution share one path. A
        # pattern the parser accepts but Ruby rejects (an empty character class such
        # as +[]+) raises +RegexpError+ from +Regexp.new+ and is re-raised the same way.
        #
        # @param string [String]
        # @return [Regexp]
        # @raise [InvalidOption] when +string+ is not a String, exceeds {MAX_PATTERN_LENGTH},
        #   carries an unsupported flag, contains nested quantifiers, or does not parse
        def self.compile_regexp_string(string)
          raise InvalidOption, 'must be a string!' unless string.is_a?(String)
          raise InvalidOption, "pattern exceeds #{MAX_PATTERN_LENGTH} characters" if string.length > MAX_PATTERN_LENGTH

          source, flags = regexp_source_and_flags(string)
          options = regexp_options(string, flags)

          expression = Regexp::Parser.parse(source, options:)
          raise InvalidOption, 'pattern contains nested quantifiers' if nested_quantifiers?(expression)

          Regexp.new(source, options)
        rescue Regexp::Parser::Error, RegexpError => error
          raise InvalidOption, error.message, [], cause: nil
        end
        private_class_method :compile_regexp_string

        # Splits an authored pattern into Regexp source and trailing flags.
        #
        # +/source/+ strips the slashes. +/source/flags+ (only ASCII letters after
        # the last slash) also returns those letters, which {regexp_options} admits
        # or rejects, so a flagged pattern never falls back to literal text.
        # Everything else is the source as written, with no flags.
        #
        # @param string [String]
        # @return [Array(String, String)] source and flag letters
        def self.regexp_source_and_flags(string)
          close = string.rindex('/')
          return [string, ''] unless string.start_with?('/') && close > 1

          flags = string[(close + 1)..]
          return [string, ''] unless flags.count('a-zA-Z') == flags.length

          [string[1...close], flags]
        end
        private_class_method :regexp_source_and_flags

        # @param string [String] the authored pattern, for the error message
        # @param flags [String] letters after the closing slash
        # @return [Integer] Regexp options
        # @raise [InvalidOption] when +flags+ holds a letter outside {FLAG_OPTIONS};
        #   a +g+ also gets a note that gsub already replaces every match
        def self.regexp_options(string, flags)
          unsupported = flags.chars.uniq - FLAG_OPTIONS.keys
          unless unsupported.empty?
            message = "pattern #{string} has unsupported regexp flags `#{unsupported.join}`; " \
                      "allowed flags: #{FLAG_OPTIONS.keys.join(', ')}"
            message += '; `g` is not needed because gsub already replaces every match' if unsupported.include?('g')
            raise InvalidOption,
                  "#{message} (wrap the text in slashes, e.g. `//news/de/`, to match it literally)"
          end

          flags.each_char.reduce(0) { |options, flag| options | FLAG_OPTIONS.fetch(flag) }
        end
        private_class_method :regexp_options

        # Star-height greater than 1: a quantified node whose subtree contains another.
        #
        # +each_expression+ yields +(node, index)+. Do not pass +&:quantified?+:
        # +Symbol#to_proc+ would forward the index into +quantified?+ (arity 0).
        #
        # @param expression [Regexp::Expression::Subexpression]
        # @return [Boolean]
        # rubocop:disable-next Style/SymbolProc
        def self.nested_quantifiers?(expression)
          expression.each_expression.any? do |node|
            node.quantified? && !node.terminal? && node.each_expression.any? { |child| child.quantified? }
          end
        end
        private_class_method :nested_quantifiers?

        ##
        # @param value [String]
        # @param context [Selectors::StepEnv]
        def initialize(value, context)
          super

          step_config = context.step_config

          @replacement = step_config[:replacement]
          @pattern = step_config[:pattern]
        end

        ##
        # @return [String]
        def call
          value.to_s.gsub(pattern, replacement)
        end

        private

        attr_accessor :replacement

        ##
        # @return [Regexp]
        def pattern
          self.class.compiled_pattern(@pattern)
        end
      end
    end
  end
end
