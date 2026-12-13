# frozen_string_literal: true

RSpec.describe Html2rss::Selectors::PostProcessors::Gsub do
  subject { described_class.new(value, context).call }

  let(:context) { Html2rss::Selectors::StepEnv.new(step_config:) }
  let(:value) { 'hello' }

  it { expect(described_class).to be < Html2rss::Selectors::PostProcessors::Base }

  context 'with args validation' do
    context 'without pattern option' do
      let(:step_config) { { replacement: 'world' } }

      it do
        expect { described_class.validate_options!(context) }
          .to raise_error(Html2rss::Selectors::PostProcessors::MissingOption, /The `pattern` option is missing in: {/)
      end
    end

    context 'without replacement option' do
      let(:step_config) { { pattern: 'world' } }

      it do
        expect { described_class.validate_options!(context) }
          .to raise_error(Html2rss::Selectors::PostProcessors::MissingOption,
                          /The `replacement` option is missing in: {/)
      end
    end

    context 'without replacement option not being a String or Hash' do
      let(:step_config) { { pattern: 'world', replacement: [] } }

      it do
        expect { described_class.validate_options!(context) }
          .to raise_error(Html2rss::Selectors::PostProcessors::InvalidType,
                          /The type of `replacement` must be String or Hash, but is: Array in: {/)
      end
    end
  end

  context 'with string pattern' do
    context 'with string replacement' do
      let(:value) { 'Foo bar and boo' }
      let(:step_config) { { pattern: 'boo', replacement: 'baz' } }

      it { is_expected.to eq 'Foo bar and baz' }
    end
  end

  context 'with pattern being a Regexp as String' do
    context 'with hash replacement' do
      let(:step_config) { { pattern: '/[eo]/', replacement: { 'e' => 3, 'o' => '*' } } }

      it { is_expected.to eq 'h3ll*' }
    end

    context 'with single character string' do
      let(:step_config) { { pattern: '/', replacement: 'X' } }

      it { is_expected.to eq 'hello' }
    end

    context 'with three character string with slashes' do
      let(:step_config) { { pattern: '/e/', replacement: 'X' } }

      it { is_expected.to eq 'hXllo' }
    end
  end

  context 'with whitespace and empty string patterns' do
    let(:step_config) { { pattern: '^\\s*$', replacement: 'Untitled' } }

    context 'with empty string' do
      let(:value) { '' }

      it { is_expected.to eq 'Untitled' }
    end

    context 'with whitespace only string' do
      let(:value) { '   ' }

      it { is_expected.to eq 'Untitled' }
    end

    context 'with mixed whitespace string' do
      let(:value) { " \t\n " }

      it { is_expected.to eq 'Untitled' }
    end

    context 'with non-empty string containing whitespace' do
      let(:value) { '  hello  ' }

      it { is_expected.to eq '  hello  ' }
    end

    context 'with newlines and tabs only' do
      let(:value) { "\n\t\n" }

      it { is_expected.to eq 'Untitled' }
    end
  end

  describe 'trailing regexp flags' do
    {
      'i ignores case' => ['/FOO/i', 'a foo', 'a X'],
      'm lets a dot match a newline' => ['/a.b/m', "a\nb", 'X'],
      'x ignores pattern whitespace' => ['/a b # comment/x', 'ab a b', 'X a b'],
      'combined im' => ['/A.B/im', "a\nb", 'X'],
      'a repeated flag' => ['/FOO/ii', 'foo', 'X'],
      'the last slash closing the pattern' => ['/a/b/i', 'A/B', 'X'],
      'no flags' => ['/foo/', 'foo FOO', 'X FOO'],
      'an unwrapped pattern' => ['foo', 'foo FOO', 'X FOO'],
      'slash-wrapped literal text with a leading slash' => ['//news/de/', 'see /news/de', 'see X'],
      'a non-letter suffix' => ['/a/1', 'x/a/1', 'xX']
    }.each do |label, (pattern, input, expected)|
      it "honors #{label}" do
        step_env = Html2rss::Selectors::StepEnv.new(step_config: { pattern:, replacement: 'X' })

        expect(described_class.new(input, step_env).call).to eq(expected)
      end
    end

    it 'keeps the options on the compiled Regexp' do
      expect(described_class.compiled_pattern('/f/mix').options)
        .to eq(Regexp::IGNORECASE | Regexp::MULTILINE | Regexp::EXTENDED)
    end

    it 'parses the source in extended mode so a comment may hold unbalanced syntax' do
      expect(described_class.compiled_pattern('/a # (/x')).to match('a')
    end

    it 'names each unsupported flag once' do
      expect { described_class.compiled_pattern('/foo/gig') }
        .to raise_error(Html2rss::InvalidOption, /unsupported regexp flags `g`;/)
    end

    it 'tells a /g author that gsub already replaces every match' do
      expect { described_class.compiled_pattern('/foo/gi') }
        .to raise_error(Html2rss::InvalidOption, /`g` is not needed because gsub already replaces every match/)
    end

    it 'adds no /g note when g is not among the unsupported flags' do
      expect { described_class.compiled_pattern('/foo/q') }
        .to raise_error(Html2rss::InvalidOption, /\A(?!.*`g` is not needed)/)
    end

    %w[/foo/g /foo/q /foo/iG /news/de].each do |pattern|
      it "rejects #{pattern} naming the pattern and the allowed flags" do
        expect { described_class.compiled_pattern(pattern) }
          .to raise_error(Html2rss::InvalidOption, /pattern #{Regexp.escape(pattern)} .*allowed flags: i, m, x/)
      end
    end
  end

  # Ordinary YAML must stay valid. Nested quantifiers, the character cap, and unparsable
  # patterns are the rejects. Overlapping alternation stays accepted (star-height residual).
  describe '.compiled_pattern' do
    let(:attempt) do
      lambda do |&build|
        build.call
      rescue Html2rss::InvalidOption => error
        error
      end
    end

    ordinary_patterns = [
      { label: 'literal replacement', pattern: 'boo', value: 'Foo bar and boo', replacement: 'baz',
        expected: 'Foo bar and baz' },
      { label: 'slash-wrapped character class', pattern: '/[eo]/', value: 'hello',
        replacement: { 'e' => 3, 'o' => '*' }, expected: 'h3ll*' },
      { label: 'whitespace-only anchor', pattern: '^\\s*$', value: '   ', replacement: 'Untitled',
        expected: 'Untitled' },
      { label: 'single quantifier', pattern: 'a+', value: 'aaa', replacement: 'b', expected: 'b' },
      { label: 'sibling quantifiers', pattern: 'a+b*', value: 'aaabbb', replacement: 'x', expected: 'x' },
      { label: 'possessive quantifier', pattern: 'a++', value: 'aaa', replacement: 'b', expected: 'b' },
      { label: 'plus inside a character class', pattern: '[a+]+', value: 'a+', replacement: 'x',
        expected: 'x' },
      { label: 'overlapping alternation', pattern: '(a|aa)+', value: 'aaa', replacement: 'x', expected: 'x' },
      { label: 'quantifier inside a group', pattern: '(a+)b', value: 'aab', replacement: 'x', expected: 'x' }
    ].freeze

    it 'compiles any string to a Regexp or raises InvalidOption, never a core error', :property do
      forall(TextGenerators.regexp_soup) do |pattern|
        outcome = attempt.call { described_class.compiled_pattern(pattern) }
        expect(outcome).to be_a(Regexp).or be_a(Html2rss::InvalidOption)
      end
    end

    it 'rejects every pattern that quantifies a group holding a quantified atom', :property do
      forall(TextGenerators.nested_quantifier_pattern) do |pattern|
        expect { described_class.compiled_pattern(pattern) }
          .to raise_error(Html2rss::InvalidOption, /nested quantifiers/)
      end
    end

    it 'raises InvalidOption for a pattern the parser accepts but Ruby rejects', :aggregate_failures do
      expect { described_class.compiled_pattern('[]') }.to raise_error(Html2rss::InvalidOption)
      expect { described_class.compiled_pattern('[z-a]') }.to raise_error(Html2rss::InvalidOption)
    end

    it 'publishes a 256-character pattern cap' do
      expect(described_class::MAX_PATTERN_LENGTH).to eq(256)
    end

    it 'exports the gsub name, the pattern cap and the description', :aggregate_failures do
      fragment = Html2rss::Selectors::SchemaExport.for_post_processor(name: :gsub, klass: described_class)

      expect(fragment.fetch(:properties).fetch(:name)).to eq(type: 'string', const: 'gsub')
      expect(fragment.fetch(:properties).fetch(:pattern)).to eq(type: 'string', maxLength: 256)
      expect(fragment.fetch(:description)).to eq(described_class::DESCRIPTION)
    end

    ordinary_patterns.each do |row|
      it "keeps #{row[:label]} valid" do
        step_config = { pattern: row[:pattern], replacement: row[:replacement] }
        env = Html2rss::Selectors::StepEnv.new(step_config:)
        expect(described_class.new(row[:value], env).call).to eq(row[:expected])
      end
    end

    %w[(a+)+ (a*)* (?:a+)+ (a+b)+ (x(a+))+].each do |pattern|
      it "rejects nested quantifiers in #{pattern}" do
        expect { described_class.compiled_pattern(pattern) }
          .to raise_error(Html2rss::InvalidOption, 'pattern contains nested quantifiers')
      end
    end

    %w[( (?) *].each do |pattern|
      it "rejects unparsable pattern #{pattern.inspect} as InvalidOption", :aggregate_failures do
        expect { described_class.compiled_pattern(pattern) }.to raise_error(Html2rss::InvalidOption) do |error|
          expect(error).not_to be_a(Regexp::Parser::Error)
        end
      end
    end

    it 're-raises the parser message as InvalidOption without a cause', :aggregate_failures do
      expect { described_class.compiled_pattern('(') }
        .to raise_error(Html2rss::InvalidOption, /\APremature end of pattern/) do |error|
          expect(error.cause).to be_nil
        end
    end

    it 'accepts String subclasses as patterns' do
      expect(described_class.compiled_pattern(Class.new(String).new('a'))).to be_a(Regexp)
    end

    it 'rejects nested quantifiers before substitution' do
      processor = described_class.new(
        'aaa',
        Html2rss::Selectors::StepEnv.new(step_config: { pattern: '(a+)+', replacement: 'x' })
      )

      expect { processor.call }.to raise_error(Html2rss::InvalidOption, 'pattern contains nested quantifiers')
    end

    it 'rejects an authored pattern longer than the character cap' do
      over = 'a' * (described_class::MAX_PATTERN_LENGTH + 1)

      expect { described_class.compiled_pattern(over) }
        .to raise_error(Html2rss::InvalidOption, "pattern exceeds #{described_class::MAX_PATTERN_LENGTH} characters")
    end

    it 'counts characters of the authored string, including surrounding slashes' do
      wrapped = "/#{'a' * described_class::MAX_PATTERN_LENGTH}/"

      expect { described_class.compiled_pattern(wrapped) }
        .to raise_error(Html2rss::InvalidOption, "pattern exceeds #{described_class::MAX_PATTERN_LENGTH} characters")
    end

    it 'accepts an authored pattern of exactly the character cap', :aggregate_failures do
      cap = described_class::MAX_PATTERN_LENGTH

      expect(described_class.compiled_pattern('a' * cap)).to be_a(Regexp)
      expect(described_class.compiled_pattern("/#{'a' * (cap - 2)}/")).to be_a(Regexp)
    end

    it 'counts characters, not bytes', :aggregate_failures do
      pattern = 'é' * 129

      expect(pattern.length).to be <= described_class::MAX_PATTERN_LENGTH
      expect(pattern.bytesize).to be > described_class::MAX_PATTERN_LENGTH
      expect(described_class.compiled_pattern(pattern)).to be_a(Regexp)
    end

    it 'strips slashes only when both ends of the pattern are slashes', :aggregate_failures do
      expect('a//b'.gsub(described_class.compiled_pattern('//'), '-')).to eq('a-b')
      expect('/a'.gsub(described_class.compiled_pattern('/a'), 'X')).to eq('X')
      expect('a/'.gsub(described_class.compiled_pattern('a/'), 'X')).to eq('X')
    end

    it 'keeps a leading or trailing slash literal when the other end is missing', :aggregate_failures do
      expect('/ab'.gsub(described_class.compiled_pattern('/ab'), 'X')).to eq('X')
      expect('ab/'.gsub(described_class.compiled_pattern('ab/'), 'X')).to eq('X')
    end

    it 'strips exactly one pair of wrapping slashes', :aggregate_failures do
      expect('a/b'.gsub(described_class.compiled_pattern('/\/b/'), 'X')).to eq('aX')
      expect('x//'.gsub(described_class.compiled_pattern('//'), 'X')).to eq('xX')
    end

    it 'rejects a non-string pattern with the exact message' do
      expect { described_class.compiled_pattern(1) }.to raise_error(Html2rss::InvalidOption, 'must be a string!')
    end
  end
end
