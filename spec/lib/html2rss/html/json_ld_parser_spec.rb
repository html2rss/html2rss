# frozen_string_literal: true

require 'timeout'

# Broken-JSON-LD cases follow the kinds of input extruct (BSD-3-Clause, scrapinghub/extruct) repairs; the
# payloads here are written for this suite.
RSpec.describe Html2rss::Html::JsonLdParser do
  describe '.parse' do
    let(:valid) { %({ "@type": "Article", "headline": "a,\\n b ]" , "x": ["//", "<!--"] }) }

    it 'returns valid JSON exactly as JSON.parse does' do
      expect(described_class.parse(valid)).to eq(JSON.parse(valid))
    end

    it 'never runs a repair rung for valid JSON' do
      allow(described_class).to receive(:repaired)
      described_class.parse(valid)

      expect(described_class).not_to have_received(:repaired)
    end

    it 'symbolizes names on request' do
      expect(described_class.parse('{"a":1}', symbolize_names: true)).to eq({ a: 1 })
    end

    it 'escapes raw control characters inside strings' do
      expect(described_class.parse(%({"headline":"line\none\ttwo"}))).to eq({ 'headline' => "line\none\ttwo" })
    end

    it 'strips comment and CDATA framing lines' do
      text = "<!--\n//<![CDATA[\n{\"headline\":\"Hi\"}\n//]]>\n-->"

      expect(described_class.parse(text)).to eq({ 'headline' => 'Hi' })
    end

    it 'strips inline CDATA framing' do
      expect(described_class.parse('<![CDATA[{"headline":"Hi"}]]>')).to eq({ 'headline' => 'Hi' })
    end

    it 'drops whole-line // comments' do
      expect(described_class.parse("{\n// note\n\"a\": 1}")).to eq({ 'a' => 1 })
    end

    it 'drops trailing commas but keeps commas in strings' do
      expect(described_class.parse('{"a":[1,2,],"b":"x,}",}')).to eq({ 'a' => [1, 2], 'b' => 'x,}' })
    end

    it 'fixes backslash-quote and \\xNN escapes' do
      expect(described_class.parse('{"a":"it\\\'s \\x41 \\\\x41"}')).to eq({ 'a' => "it's A \\x41" })
    end

    it 'parses concatenated values into an Array' do
      expect(described_class.parse('{"a":1}{"b":2}')).to eq([{ 'a' => 1 }, { 'b' => 2 }])
    end

    it 'parses comma-separated top-level values and flattens arrays' do
      expect(described_class.parse('{"a":1},[{"b":2}]')).to eq([{ 'a' => 1 }, { 'b' => 2 }])
    end

    it 'splits concatenated values after multibyte text' do
      expect(described_class.parse('{"a":"é"}{"b":"ü"}')).to eq([{ 'a' => 'é' }, { 'b' => 'ü' }])
    end

    it 'HTML-unescapes then repairs' do
      expect(described_class.parse('{&quot;headline&quot;:&quot;Hi&quot;,}')).to eq({ 'headline' => 'Hi' })
    end

    it 'combines rungs' do
      text = "<!--\n{\"a\":\"x\ny\\'s\",}\n-->"

      expect(described_class.parse(text)).to eq({ 'a' => "x\ny's" })
    end

    ["{\"a\":\"x\ny\"}", '{"a":1,}', '{"a":"\\x41"}', '{"a":1}{"a":2}'].each do |text|
      it "symbolizes names after repairing #{text.inspect}" do
        expect([described_class.parse(text, symbolize_names: true)].flatten.flat_map(&:keys).uniq).to eq([:a])
      end
    end

    it 'keeps the other escapes when fixing invalid ones' do
      expect(described_class.parse('{"a":"q\\"\\n\\u0041\\\\\\\'",}')).to eq({ 'a' => "q\"\nA\\'" })
    end

    it 'does not unescape HTML entities that sit inside valid strings' do
      expect(described_class.parse('{"a":"say &quot;hi&quot;",}')).to eq({ 'a' => 'say &quot;hi&quot;' })
    end

    ['-->', '<!--', '<![CDATA[', ']]>', '/*<![CDATA[*/', '/*]]>*/', '//<![CDATA[', '//]]>'].each do |framing|
      it "drops a #{framing} line" do
        expect(described_class.parse("#{framing}\n{\"a\":1}\n#{framing}")).to eq({ 'a' => 1 })
      end
    end

    it 'strips whitespace around framing' do
      expect(described_class.parse("\n  <!-- {\"a\":1} -->  \n")).to eq({ 'a' => 1 })
    end

    it 'cuts concatenated values only at the outermost close' do
      expect(described_class.parse('{"a":{"b":[1]}} {"c":2}')).to eq([{ 'a' => { 'b' => [1] } }, { 'c' => 2 }])
    end

    it 'ignores brackets inside strings and escaped quotes when cutting' do
      text = '{"a":"}{ \\" ]["}{"b":"\\\\"}'

      expect(described_class.parse(text)).to eq([{ 'a' => '}{ " ][' }, { 'b' => '\\' }])
    end

    it 'skips separators between concatenated values' do
      expect(described_class.parse(" ,\n{\"a\":1} , {\"b\":2} \n")).to eq([{ 'a' => 1 }, { 'b' => 2 }])
    end

    it 'flattens concatenated arrays and keeps scalars' do
      expect(described_class.parse('[1][2,3]')).to eq([1, 2, 3])
    end

    it 'symbolizes names after HTML-unescaping' do
      expect(described_class.parse('{&quot;a&quot;:1,}', symbolize_names: true)).to eq({ a: 1 })
    end

    it 'cuts values that end right after a string' do
      expect(described_class.parse('{"a":"x"}{"b":"y"}')).to eq([{ 'a' => 'x' }, { 'b' => 'y' }])
    end

    it 'drops indented framing lines' do
      expect(described_class.parse("  <!--  \n\t{\"a\":1}\n  -->")).to eq({ 'a' => 1 })
    end

    it 'drops a broken value between good ones' do
      expect(described_class.parse('{"a":1}}{"b":2}{"c":3}')).to eq([{ 'a' => 1 }, { 'c' => 3 }])
    end

    it 'flattens concatenated arrays one level only' do
      expect(described_class.parse('[[1]][[2]]')).to eq([[1], [2]])
    end

    it 'drops indented framing lines inside the text' do
      expect(described_class.parse("{\n  -->\n\"a\":1}")).to eq({ 'a' => 1 })
    end

    it 'drops every trailing comma in one run of structure' do
      expect(described_class.parse('{"a":[[1,],],}')).to eq({ 'a' => [[1]] })
    end

    it 'parses three concatenated values and a trailing scalar' do
      expect(described_class.parse('{"a":1}{"b":2}{"c":3} "tail"')).to eq([{ 'a' => 1 }, { 'b' => 2 }, { 'c' => 3 },
                                                                           'tail'])
    end

    it 'runs the repairs once on entity-free input that cannot be repaired' do
      allow(described_class).to receive(:repaired).and_call_original

      swallowing_parse_errors('{"a":1 {"b":')

      expect(described_class).to have_received(:repaired).once
    end

    it 'runs the repairs twice when entities may hide the JSON' do
      allow(described_class).to receive(:repaired).and_call_original

      swallowing_parse_errors('{&amp;"a":1 {"b":')

      expect(described_class).to have_received(:repaired).twice
    end

    it 'raises when nothing helps' do
      expect { described_class.parse('not json at all {') }.to raise_error(JSON::ParserError)
    end

    it 'returns the one parsable value of two chunks as an Array' do
      expect(described_class.parse('{"a":1} garbage')).to eq([{ 'a' => 1 }])
    end

    it 'keeps null and false chunks of concatenated values' do
      expect(described_class.parse('[1] [null] [false]')).to eq([1, nil, false])
    end

    it 'raises when no chunk parses' do
      expect { described_class.parse('{"a":1 {"b":&amp;') }.to raise_error(JSON::ParserError, 'no JSON value found')
    end

    it 'decodes a run of \\xNN escapes as UTF-8 when valid' do
      expect(described_class.parse('{"a":"caf\\xc3\\xa9",}')).to eq({ 'a' => 'café' })
    end

    it 'falls back to Latin-1 per byte for an invalid UTF-8 run' do
      expect(described_class.parse('{"a":"caf\\xe9",}')).to eq({ 'a' => 'café' })
    end

    it 'keeps a decoded quote or backslash escaped' do
      expect(described_class.parse('{"a":"\\x22\\x5c",}')).to eq({ 'a' => '"\\' })
    end

    it 'repairs null and false documents without reading them as failure' do
      expect([described_class.parse('<!-- null -->'), described_class.parse('<!-- false -->')]).to eq([nil, false])
    end

    it 'terminates on adversarial input' do
      inputs = ['"' * 20_000, '\\"' * 10_000, ',' * 20_000, "{#{'[' * 5_000}", "#{'{"a":1}' * 2_000}x",
                '"\\' * 10_000, "#{', ' * 5_000}}", '&amp;' * 5_000, "//\n" * 5_000, "\u0001" * 10_000]

      expect { inputs.each { |input| Timeout.timeout(5) { swallowing_parse_errors(input) } } }.not_to raise_error
    end

    {
      'concatenated objects' => ->(count) { '{}' * count },
      'concatenated non-ASCII objects' => ->(count) { '{"é":"ü"}' * count },
      'trailing commas' => ->(count) { "{\"a\":[#{'1,' * count}]}" },
      'control characters' => ->(count) { %({"a":"#{"\n" * count}"}) }
    }.each do |name, build|
      it "scales linearly on #{name}" do
        time_of = ->(count) { timed { swallowing_parse_errors(build.call(count)) } }
        small = Array.new(2) { time_of.call(20_000) }.min
        large = Array.new(2) { time_of.call(80_000) }.min

        expect(large).to be < [small * 8, 0.05].max
      end
    end

    it 'terminates on random byte soup' do
      alphabet = ['"', '\\', ',', '{', '}', '[', ']', "\n", ' ', 'a', '&', '<!--', '//', "'", 'x4']
      rng = Random.new(755)
      soups = Array.new(200) { Array.new(rng.rand(1..200)) { alphabet[rng.rand(alphabet.size)] }.join }

      expect { Timeout.timeout(10) { soups.each { |soup| swallowing_parse_errors(soup) } } }.not_to raise_error
    end

    def timed
      started = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
      yield
      Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - started
    end

    def swallowing_parse_errors(input)
      described_class.parse(input)
    rescue JSON::ParserError
      nil
    end
  end
end
