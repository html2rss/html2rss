# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::RequestService::Response do
  subject(:instance) { described_class.new(body:, headers:, url: Html2rss::Url.from_absolute('https://example.com')) }

  let(:build_response) do
    lambda do |body, content_type|
      headers = content_type ? { 'Content-Type' => content_type } : {}
      described_class.new(body:, headers:, url: Html2rss::Url.from_absolute('https://example.com'))
    end
  end

  describe '#successful?' do
    { nil => true, 199 => false, 200 => true, 299 => true, 300 => false, 404 => false }.each do |status, expected|
      it "is #{expected} for status #{status.inspect}" do
        response = described_class.new(body: '', url: Html2rss::Url.from_absolute('https://example.com'), status:)

        expect(response.successful?).to be(expected)
      end
    end
  end

  describe '#headers' do
    subject(:returned_headers) { instance.headers }

    let(:body) { nil }
    let(:headers) { { key: 42 } }

    it 'returns hash w/ string keys', :aggregate_failures do
      expect(returned_headers).to eq('key' => 42)
      expect(returned_headers).not_to be headers
    end
  end

  describe '#content_type' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    let(:body) { '' }

    context 'when the response uses canonical header casing' do
      let(:headers) { { 'Content-Type' => 'text/html' } }

      it 'looks up the header case-insensitively' do
        expect(instance.content_type).to eq('text/html')
      end
    end
  end

  describe '#json_response?' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    [
      { content_type: 'application/json', label: 'application/json' },
      { content_type: 'text/json', label: 'text/json' },
      { content_type: 'text/json; charset=utf-8', label: 'text/json with charset' },
      { content_type: 'application/feed+json', label: 'application/feed+json' },
      { content_type: 'application/vnd.api+json', label: 'application/vnd.api+json' }
    ].each do |example|
      context "when Content-Type is #{example[:label]}" do
        let(:body) { '[]' }
        let(:headers) { { 'content-type' => example[:content_type] } }

        it 'is a JSON body, not HTML and not a syndication feed', :aggregate_failures do
          expect(instance.json_response?).to be true
          expect(instance.html_response?).to be false
          expect(instance.feed_response?).to be false
        end
      end
    end

    context 'when Content-Type is application/rss+xml' do
      let(:body) { '<?xml version="1.0"?><rss version="2.0"></rss>' }
      let(:headers) { { 'content-type' => 'application/rss+xml' } }

      it 'is a syndication feed, not JSON', :aggregate_failures do
        expect(instance.json_response?).to be false
        expect(instance.feed_response?).to be true
      end
    end
  end

  describe '#html_response?' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    [
      { content_type: '', label: 'empty' },
      { content_type: 'unknown/unknown', label: 'unknown' },
      { content_type: 'application/unknown', label: 'application/unknown' },
      { content_type: '*/*', label: 'wildcard' },
      { content_type: 'not a mime type', label: 'unparsable' }
    ].each do |example|
      context "when Content-Type is #{example[:label]} and the body looks like HTML" do
        let(:body) { "<!DOCTYPE html><html><body><div>#{example[:label]}</div></body></html>" }
        let(:headers) { example[:content_type].empty? ? {} : { 'content-type' => example[:content_type] } }

        it 'treats sniffed HTML as an HTML response so Capture and Inspect do not skip SST' do
          expect(instance.html_response?).to be true
        end
      end
    end

    %w[text/plain application/octet-stream].each do |type|
      context "when Content-Type is #{type} and the body looks like HTML" do
        let(:body) { '<!DOCTYPE html><html><body><div>x</div></body></html>' }
        let(:headers) { { 'content-type' => type } }

        it 'trusts the header: the response is not HTML' do
          expect(instance.html_response?).to be false
        end
      end
    end

    context 'when the response is JSON' do
      let(:body) { '{"html":"<html></html>"}' }
      let(:headers) { { 'content-type' => 'application/json' } }

      it 'does not treat JSON as HTML even when the payload mentions markup' do
        expect(instance.html_response?).to be false
      end
    end

    context 'when Content-Type is octet-stream and the body is not HTML' do
      let(:body) { "PK\x03\x04not-html" }
      let(:headers) { { 'content-type' => 'application/octet-stream' } }

      it { expect(instance.html_response?).to be false }
    end

    context 'when the response is RSS' do
      let(:body) { '<?xml version="1.0"?><rss version="2.0"><channel></channel></rss>' }
      let(:headers) { { 'content-type' => 'application/rss+xml' } }

      it { expect(instance.html_response?).to be false }
    end
  end

  describe '#feed_response?' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    context 'when Content-Type advertises RSS' do
      {
        ['{"version": "https://jsonfeed.org/version/1.1", "items": []}', 'application/feed+json'] => true,
        ['{"version": "https://jsonfeed.org/version/1.0", "items": []}', 'application/json; charset=utf-8'] => true,
        ['  {"version":"https:\\/\\/jsonfeed.org\\/version\\/1.1"}', 'text/plain'] => false,
        ['{"version": "https://jsonfeed.org/version/1.1"}', nil] => false,
        ['{"version": "https://jsonfeed.org/version/1.1"}', 'text/html'] => false,
        ['{"title": "plain json", "items": []}', 'application/json'] => false,
        ['{"version": "https://jsonfeed.org/version/1.1"}', 'TEXT/HTML; charset=utf-8'] => false,
        ["{\"version\": \"https://jsonfeed.org/version/1.1\", \"title\": \"caf\xE9\"}".dup.force_encoding('UTF-8'),
         'application/json'] => true,
        ["{\"title\": \"#{'x' * 1100}\", \"version\": \"https://jsonfeed.org/version/1.1\"}",
         'application/json'] => false,
        ["{\"items\": [{\"note\": \"#{'x' * 1100}\", \"v\": \"https://jsonfeed.org/version/1\"}]}", nil] => false,
        ["{\"title\": \"#{'x' * 200}\", \"version\": \"https://jsonfeed.org/version/1.1\"}",
         'application/json'] => true,
        ['[{"version": "https://jsonfeed.org/version/1.1"}]', 'application/json'] => false
      }.each do |(body, type), expected|
        it "makes feed_response? #{expected} for JSON body #{body[0, 24].inspect} as #{type.inspect}" do
          expect(build_response.call(body, type).feed_response?).to be(expected)
        end
      end

      let(:body) { '<?xml version="1.0"?><rss version="2.0"></rss>' }
      let(:headers) { { 'content-type' => 'application/rss+xml' } }

      it { expect(instance.feed_response?).to be true }
    end

    context 'when Content-Type is text/plain and the body looks like Atom' do
      let(:body) { '<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"></feed>' }
      let(:headers) { { 'content-type' => 'text/plain' } }

      it { expect(instance.feed_response?).to be false }
    end

    context 'when the response is HTML' do
      let(:body) { '<!DOCTYPE html><html><body>hi</body></html>' }
      let(:headers) { { 'content-type' => 'text/html' } }

      it { expect(instance.feed_response?).to be false }
    end

    context 'when Content-Type is image/svg+xml' do
      let(:body) { '<svg xmlns="http://www.w3.org/2000/svg"></svg>' }
      let(:headers) { { 'content-type' => 'image/svg+xml' } }

      it { expect(instance.feed_response?).to be false }
    end
  end

  describe '#parsed_body' do
    subject(:parsed_body) { instance.parsed_body }

    context 'when the response is HTML' do
      let(:body) do
        <<-HTML
      <html>
        <body>
          <!-- This is a comment -->
          <div>Hello World</div>
        </body>
      </html>
        HTML
      end
      let(:headers) { { 'content-type' => 'text/html' } }

      it { expect(parsed_body).to be_frozen }

      it 'parses the body and removes comments', :aggregate_failures do
        expect(parsed_body.at_xpath('//comment()')).to be_nil
        expect(parsed_body.at_css('div').text).to eq('Hello World')
      end
    end

    context 'when the response is JSON' do
      let(:body) { '{"key": "value"}' }
      let(:headers) { { 'content-type' => 'application/json' } }

      it { expect(parsed_body).to be_frozen }

      it 'parses the body as JSON' do
        expect(parsed_body).to eq({ key: 'value' })
      end
    end

    context 'when Content-Type is text/json' do
      let(:body) { '[{"name":"Example App"}]' }
      let(:headers) { { 'content-type' => 'text/json' } }

      it 'parses the body as JSON so listing URLs are not UnsupportedResponseContentType' do
        expect(parsed_body).to eq([{ name: 'Example App' }])
      end
    end

    context 'when the response content type is not supported' do
      let(:body) { 'Some unsupported content' }
      let(:headers) { { 'content-type' => 'text/plain' } }

      it 'raises an UnsupportedResponseContentType error' do
        expect do
          parsed_body
        end.to raise_error(Html2rss::RequestService::UnsupportedResponseContentType,
                           %r{Content-Type "text/plain"})
      end
    end

    [
      { content_type: '', label: 'empty' },
      { content_type: 'unknown/unknown', label: 'unknown' },
      { content_type: 'application/unknown', label: 'application/unknown' },
      { content_type: '*/*', label: 'wildcard' },
      { content_type: 'not a mime type', label: 'unparsable' }
    ].each do |example|
      context "when Content-Type is #{example[:label]} and the body looks like HTML" do
        let(:body) { "<!DOCTYPE html><html><body><div>#{example[:label]}</div></body></html>" }
        let(:headers) { example[:content_type].empty? ? {} : { 'content-type' => example[:content_type] } }

        it 'parses the HTML document' do
          expect(parsed_body.at_css('div').text).to eq(example[:label])
        end
      end
    end

    %w[text/plain application/octet-stream].each do |type|
      context "when Content-Type is #{type} and the body looks like HTML" do
        let(:body) { '<!DOCTYPE html><html><body><div>x</div></body></html>' }
        let(:headers) { { 'content-type' => type } }

        it 'trusts the header and raises UnsupportedResponseContentType' do
          expect { parsed_body }.to raise_error(Html2rss::RequestService::UnsupportedResponseContentType,
                                                /Content-Type "#{type}"/)
        end
      end
    end

    context 'when Content-Type is octet-stream and the body is not HTML' do
      let(:body) { "PK\x03\x04not-html" }
      let(:headers) { { 'content-type' => 'application/octet-stream' } }

      it 'raises UnsupportedResponseContentType' do
        expect { parsed_body }
          .to raise_error(Html2rss::RequestService::UnsupportedResponseContentType,
                          %r{Content-Type "application/octet-stream"})
      end
    end

    [
      { content_type: 'application/xml', label: 'application/xml' },
      { content_type: 'text/xml', label: 'text/xml' },
      { content_type: 'application/rss+xml', label: 'a feed type' }
    ].each do |example|
      context "when HTML is mislabeled as #{example[:label]}" do
        let(:body) { '<!DOCTYPE html><html><body><p>page</p></body></html>' }
        let(:headers) { { 'content-type' => example[:content_type] } }

        it 'trusts the header and raises UnsupportedResponseContentType', :aggregate_failures do
          expect(build_response.call(body, example[:content_type]).html_response?).to be(false)
          expect { parsed_body }.to raise_error(Html2rss::RequestService::UnsupportedResponseContentType,
                                                /expected HTML, JSON or a feed/)
        end
      end
    end

    context 'when a body labelled application/json is not JSON' do
      let(:body) { '<html><body>not json</body></html>' }
      let(:headers) { { 'content-type' => 'application/json' } }

      it 'raises MalformedResponse, not JSON::ParserError', :aggregate_failures do
        expect { parsed_body }.to raise_error(Html2rss::RequestService::MalformedResponse,
                                              %r{labelled application/json is not valid JSON})
        expect(Html2rss::RequestService::MalformedResponse.new.kind).to eq(:upstream_status)
      end
    end

    context 'when a feed is served as application/xml' do
      let(:body) { '<?xml version="1.0"?><rss version="2.0"><channel/></rss>' }
      let(:headers) { { 'content-type' => 'application/xml' } }

      it { expect(build_response.call(body, 'application/xml').feed_response?).to be(true) }
    end

    [
      {
        label: 'Content-Type charset',
        headers: { 'content-type' => 'text/html; charset=windows-1252' },
        html: '<!DOCTYPE html><html><body><h1>Caffè</h1></body></html>'
      },
      {
        label: 'meta charset',
        headers: { 'content-type' => 'text/html' },
        html: '<!DOCTYPE html><html><head><meta charset="windows-1252"></head>' \
              '<body><h1>Caffè</h1></body></html>'
      }
    ].each do |example|
      context "when windows-1252 HTML uses #{example[:label]}" do
        let(:body) { example[:html].encode('Windows-1252').force_encoding(Encoding::UTF_8) }
        let(:headers) { example[:headers] }

        it 'decodes Caffè instead of mojibake' do
          expect(parsed_body.at_css('h1').text).to eq('Caffè')
        end
      end
    end

    {
      'gb2312' => '镕', 'gbk' => '镕', 'x-gbk' => '镕', 'gb_2312-80' => '镕', 'GB2312' => '镕', 'X-GBK' => '镕',
      'big5' => '啫', 'cn-big5' => '啫', 'csbig5' => '啫', 'x-x-big5' => '啫', 'X-X-BIG5' => '啫'
    }.each do |label, char|
      {
        'Content-Type charset' => [{ 'content-type' => "text/html; charset=#{label}" }, ''],
        'meta charset' => [{ 'content-type' => 'text/html' }, %(<meta charset="#{label}">)]
      }.each do |source, (header_set, meta)|
        context "when #{label} HTML via #{source} contains #{char}" do
          let(:encoding) { char == '啫' ? 'Big5-HKSCS' : 'GB18030' }
          let(:body) do
            "<!DOCTYPE html><html><head>#{meta}</head><body><h1>中文#{char}</h1></body></html>"
              .encode(encoding).force_encoding(Encoding::UTF_8)
          end
          let(:headers) { header_set }

          it 'decodes the page fully', :aggregate_failures do
            expect(parsed_body.at_css('h1').text).to eq("中文#{char}")
          end
        end
      end
    end

    [
      ['keeps ‧ (a145) as Big5 maps it', 'big5', 'a145', '‧'],
      ['keeps € (a3e1) as Big5 maps it', 'big5', 'a3e1', '€'],
      ['keeps ＼ (a240) as Big5 maps it', 'big5', 'a240', '＼'],
      ['decodes HKSCS-only 啫 (94dc) fully', 'big5', '94dc', '啫'],
      ['scrubs a page mixing € and 啫: no single decoder maps both', 'big5', 'a3e194dc', "\uFFFD" * 3],
      ['decodes big5-hkscs as Big5-HKSCS only: c6a1 is ①, not private use', 'big5-hkscs', 'c6a1', '①'],
      ['decodes cp950 as UTF-8: it is no WHATWG label', 'cp950', '8140', "\uFFFD@"],
      ['decodes iso-8859-1 as windows-1252: 93/94 are curly quotes', 'iso-8859-1', '93619394', "\u201Ca\u201C\u201D"],
      ['decodes us-ascii as windows-1252', 'us-ascii', '93e894', "\u201C\u00E8\u201D"],
      ['decodes ascii as windows-1252', 'ascii', '80', "\u20AC"],
      ['decodes latin1 as windows-1252', 'latin1', 'e8', "\u00E8"],
      ['decodes l1 as windows-1252', 'l1', 'e8', "\u00E8"],
      ['decodes windows-1252 undefined bytes to C1 controls', 'windows-1252', '818d8f909d',
       "\u0081\u008D\u008F\u0090\u009D"],
      ['decodes windows-1250 undefined byte 0x81 as its C1 control', 'windows-1250', '6181', "a\u0081"],
      ['decodes iso-8859-9 as windows-1254: 0x8E stays U+008E, as before', 'iso-8859-9', '8e', "\u008E"],
      ['decodes iso-8859-11 as windows-874: 0x80 is the euro sign in the WHATWG index', 'iso-8859-11', '80', '€'],
      ['decodes windows-874 0xDB, undefined in the WHATWG index, as one U+FFFD', 'windows-874', 'a1db', 'ก�'],
      ['decodes windows-949 as EUC-KR (CP949)', 'windows-949', 'b0a1', "\uAC00"],
      ['decodes macintosh as Mac Roman', 'macintosh', '8e', "\u00E9"],
      ["decodes shift_jis as Windows-31J: 878a is \u3231", 'shift_jis', '878a', "\u3231"],
      ['decodes utf8 as UTF-8', 'utf8', 'c3a8', "\u00E8"],
      ['decodes x-user-defined high bytes to U+F780..U+F7FF', 'x-user-defined', '4180ff', "A\uF780\uF7FF"],
      ['decodes gbk byte 0x80 as €', 'gbk', '80', '€'],
      ['decodes gbk-only 镕 (e946) under the gb2312 label', 'gb2312', 'e946', '镕'],
      ['decodes gb2312 with GBK-only byte 0x80 as 中€ (GB2312 fails, GBK takes it)', 'gb2312', 'd6d080', '中€'],
      ['known limit: gbk page mixing 0x80 and a GB18030 four-byte sequence is scrubbed', 'gbk', 'd6d08081308130',
       "\uFFFD\u0400\uFFFD0\uFFFD0"],
      ['known limit: big5 page with a two-code-point HKSCS code (8862) is scrubbed', 'big5', 'a4a48862',
       "\uFFFD\uFFFD\uFFFDb"],
      ['scrubs an unresolvable internal label instead of raising', 'internal', 'ffff', "\uFFFD" * 2]
    ].each do |name, label, hex, expected|
      context "when a #{label} page contains bytes #{hex}" do
        let(:body) { "<h1>#{[hex].pack('H*')}</h1>".b.force_encoding(Encoding::UTF_8) }
        let(:headers) { { 'content-type' => "text/html; charset=#{label}" } }

        it(name) { expect(parsed_body.at_css('h1').text).to eq(expected) }
      end
    end

    context 'when windows-1251 HTML is labeled' do
      let(:body) { '<meta charset="windows-1251"><h1>Привет</h1>'.encode('Windows-1251').force_encoding(Encoding::UTF_8) }
      let(:headers) { { 'content-type' => 'text/html' } }

      it('decodes it as windows-1251') { expect(parsed_body.at_css('h1').text).to eq('Привет') }
    end

    %w[UTF-7 Emacs-Mule EUC-TW].each do |label|
      {
        'Content-Type charset' => [{ 'content-type' => "text/html; charset=#{label}" }, ''],
        'meta charset' => [{ 'content-type' => 'text/html' }, %(<meta charset="#{label}">)]
      }.each do |source, (header_set, meta)|
        context "when a #{label} page (no converter) is labeled via #{source}" do
          let(:body) { "#{meta}<h1>Caffè</h1>" }
          let(:headers) { header_set }

          it('falls back to the UTF-8 scrub') { expect(parsed_body.at_css('h1').text).to eq('Caffè') }
        end
      end
    end

    %w[UTF-16 UTF-32 ISO-2022-JP].each do |label|
      context "when a #{label}-labeled page holds invalid #{label} bytes (a UTF-8 body)" do
        let(:body) { '<h1>Caffè</h1>' }
        let(:headers) { { 'content-type' => "text/html; charset=#{label}" } }

        it('falls back to the UTF-8 scrub') { expect(parsed_body.at_css('h1').text).to eq('Caffè') }
      end
    end

    {
      'BOM-prefixed UTF-16' => ['UTF-16', '<h1>Caffè</h1>', 'Caffè'],
      'real ISO-2022-JP' => ['ISO-2022-JP', '<h1>日本語</h1>', '日本語']
    }.each do |name, (label, html, expected)|
      context "when #{name} bytes are labeled #{label}" do
        let(:body) { html.encode(label).force_encoding(Encoding::UTF_8) }
        let(:headers) { { 'content-type' => "text/html; charset=#{label}" } }

        it('decodes the page') { expect(parsed_body.at_css('h1').text).to eq(expected) }
      end
    end

    %w[hz-gb-2312 iso-2022-cn iso-2022-kr replacement].each do |label|
      context "when the page is labeled #{label}" do
        let(:body) { "<h1>Caff\xE8</h1>".b }
        let(:headers) { { 'content-type' => "text/html; charset=#{label}" } }

        it('decodes the whole page to a single U+FFFD') { expect(parsed_body.text).to eq("\uFFFD") }
      end
    end

    context 'when the charset label is unknown' do
      let(:body) { '<h1>Caffè</h1>' }
      let(:headers) { { 'content-type' => 'text/html; charset=x-nonsense' } }

      it('falls back to UTF-8') { expect(parsed_body.at_css('h1').text).to eq('Caffè') }
    end
  end

  describe '#initialize' do
    let(:url) { Html2rss::Url.from_absolute('https://example.com') }
    let(:empty_meta) { described_class::EMPTY_TRANSPORT_META }
    let(:empty_captures) { described_class::EMPTY_CAPTURED_RESPONSES }

    it 'exposes body, url and status', :aggregate_failures do
      response = described_class.new(body: 'b', url:, status: 204)

      expect(response).to have_attributes(body: 'b', url:, status: 204, headers: {})
    end

    it 'stringifies header names but keeps header values as given', :aggregate_failures do
      response = described_class.new(body: 'b', url:, headers: { key: 42 })

      expect(response.headers).to eq('key' => 42)
      expect(response.headers.keys).to all(be_a(String))
    end

    it 'defaults status to nil and shares the frozen empty telemetry', :aggregate_failures do
      response = described_class.new(body: 'b', url:)

      expect(response.status).to be_nil
      expect(response.transport_meta).to equal(empty_meta)
      expect(response.captured_responses).to equal(empty_captures)
    end

    it 'treats nil and empty telemetry as the shared empty values', :aggregate_failures do
      response = described_class.new(body: 'b', url:, headers: nil, transport_meta: nil, captured_responses: nil)
      other = described_class.new(body: 'b', url:, transport_meta: {}, captured_responses: [])

      expect(response.headers).to eq({})
      expect([response.transport_meta, other.transport_meta]).to all(equal(empty_meta))
      expect([response.captured_responses, other.captured_responses]).to all(equal(empty_captures))
    end

    it 'freezes provided telemetry', :aggregate_failures do
      response = described_class.new(body: 'b', url:, transport_meta: { a: 1 }, captured_responses: [{ b: 2 }])

      expect(response.transport_meta).to eq(a: 1)
      expect(response.transport_meta).to be_frozen
      expect(response.captured_responses).to eq([{ b: 2 }])
      expect(response.captured_responses).to be_frozen
    end

    it 'defaults cookies to the shared frozen empty map', :aggregate_failures do
      response = described_class.new(body: 'b', url:)

      expect(described_class::EMPTY_COOKIES).to be_frozen
      expect(response.cookies).to equal(described_class::EMPTY_COOKIES)
    end

    it 'freezes provided cookies', :aggregate_failures do
      response = described_class.new(body: 'b', url:, cookies: { 'datadome' => 'abc' })

      expect(response.cookies).to eq('datadome' => 'abc')
      expect(response.cookies).to be_frozen
    end

    it 'treats nil and empty cookies as the shared empty map', :aggregate_failures do
      expect(described_class.new(body: 'b', url:, cookies: nil).cookies).to equal(described_class::EMPTY_COOKIES)
      expect(described_class.new(body: 'b', url:, cookies: {}).cookies).to equal(described_class::EMPTY_COOKIES)
    end
  end

  describe '#json_response?' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    {
      'application/json' => true, 'APPLICATION/JSON; charset=utf-8' => true, ' application/json ' => true,
      'application/ld+json' => true, 'text/json' => true, 'application/jsonp' => false,
      'text/plain; profile="x/json"' => false, 'application/rss+xml' => false, '' => false
    }.each do |type, expected|
      it "is #{expected} for #{type.inspect}" do
        expect(build_response.call('', type).json_response?).to be(expected)
      end
    end
  end

  describe '#feed_content_type?' do
    {
      'application/rss+xml' => true, 'application/atom+xml' => true, 'application/rss' => false,
      'application/atom' => false, 'application/rdf+xml' => true,
      'APPLICATION/RSS+XML; charset=utf-8' => true, 'text/xml' => false,
      'application/xml' => false, 'text/html; x=rss' => false, 'application/json; x=rss' => false, '' => false
    }.each do |type, expected|
      it "makes feed_response? #{expected} for header #{type.inspect} with an empty body" do
        expect(build_response.call('', type).feed_response?).to be(expected)
      end
    end
  end

  describe '#feed_looking_body?' do
    {
      '<rss version="2.0">' => true, '<feed xmlns="x">' => true, '<feed version="1">' => true,
      '<RSS>' => false, '<?xml version="1.0"?><!-- c --><rss>' => true,
      '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns="http://purl.org/rss/1.0/">' => true,
      '<rdf:RDF xmlns:rdf="x">' => false, '<feed>' => true, 'plain text' => false,
      '<!DOCTYPE html><rss>' => false, "<html>\n<feed xmlns" => false,
      "#{' ' * 1437}<rss" => true, "#{' ' * 1442}<rss" => false
    }.each do |body, expected|
      it "makes feed_response? #{expected} for unlabeled body #{body[0, 30].inspect}" do
        expect(build_response.call(body, nil).feed_response?).to be(expected)
      end
    end

    it 'reads the JSON Feed marker only within the first 1024 bytes', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      marker = 'https://jsonfeed.org/version/'
      head = '{"v":"'
      at_edge = "#{head}#{'x' * (1024 - head.size - marker.size)}#{marker}1.1\"}"
      past_edge = "#{head}#{'x' * (1025 - head.size - marker.size)}#{marker}1.1\"}"

      expect(build_response.call(at_edge, 'application/json').feed_response?).to be(true)
      expect(build_response.call(past_edge, 'application/json').feed_response?).to be(false)
    end

    it 'does not sniff a feed body when the response is JSON' do
      expect(build_response.call('<rss>', 'application/json').feed_response?).to be(false)
    end

    it 'treats a nil body as an empty unlabeled body' do
      expect(build_response.call(nil, nil).feed_response?).to be(false)
    end

    it 'does not raise on an unlabeled body with invalid UTF-8', :aggregate_failures do
      response = build_response.call("<rss>\xFF".dup.force_encoding('UTF-8'), nil)

      expect(response.feed_response?).to be(true)
      expect(response.html_response?).to be(false)
    end
  end

  describe '#html_looking_body?' do
    {
      '<!DOCTYPE html><p>' => true, "  \n<!doctype HTML>" => true, '<html lang="en">' => true, '<HTML>' => true,
      '<!DOCTYPE svg>' => false, 'x <html>' => false, '<div>' => true, '<meta charset=utf-8>' => false,
      '<htmlx>' => false, '' => false
    }.each do |body, expected|
      it "makes html_response? #{expected} for unlabeled body #{body.inspect}" do
        expect(build_response.call(body, nil).html_response?).to be(expected)
      end
    end

    it 'sniffs an HTML body that carries invalid UTF-8 bytes' do
      response = build_response.call("<html>\xFF".dup.force_encoding(Encoding::UTF_8), nil)

      expect(response.html_response?).to be(true)
    end
  end

  describe '#html_response?' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    it 'treats text/html as html regardless of body, but never json or feed types', :aggregate_failures do
      expect(build_response.call('{}', 'text/html').html_response?).to be(true)
      expect(build_response.call('<html>', 'application/json').html_response?).to be(false)
      expect(build_response.call('<html><rss>', 'application/rss+xml').html_response?).to be(false)
    end
  end

  describe '#feed_response?' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    it 'never sniffs feed markers out of json or html bodies', :aggregate_failures do
      expect(build_response.call('<rss>', 'application/json').feed_response?).to be(false)
      expect(build_response.call('<html><rss>', nil).feed_response?).to be(false)
      expect(build_response.call('<rss>', nil).feed_response?).to be(true)
    end

    it 'memoizes feed detection', :aggregate_failures do
      response = build_response.call('', 'application/rss+xml')

      expect(response.feed_response?).to be(true)

      response.headers['content-type'] = 'text/html'
      expect(response.feed_response?).to be(true)
    end

    it 'memoizes a negative feed detection too', :aggregate_failures do
      response = build_response.call('<rss>', 'application/json')

      expect(response.feed_response?).to be(false)

      response.headers['content-type'] = 'application/rss+xml'
      expect(response.feed_response?).to be(false)
    end
  end

  describe '#header' do
    it 'looks up headers case-insensitively', :aggregate_failures do
      response = described_class.new(body: '', headers: { 'CONTENT-TYPE' => 'application/rss+xml' },
                                     url: Html2rss::Url.from_absolute('https://example.com'))

      expect(response.content_type).to eq('application/rss+xml')
      expect(response.headers.fetch('CONTENT-TYPE')).to eq('application/rss+xml')
    end

    it 'ignores headers with other names' do
      response = described_class.new(body: '', headers: { 'X-Content-Type' => 'text/html' },
                                     url: Html2rss::Url.from_absolute('https://example.com'))

      expect(response.content_type).to eq('')
    end

    it 'returns the value of a public lookup, nil when absent', :aggregate_failures do
      response = described_class.new(body: '', headers: { 'X-Test' => 'v' },
                                     url: Html2rss::Url.from_absolute('https://example.com'))

      expect(response.header('x-test')).to eq('v')
      expect(response.header('x-other')).to be_nil
    end

    it 'prefers an exact-case header key over a case-insensitive match', :aggregate_failures do
      headers = { 'Content-Type' => 'text/plain', 'content-type' => 'application/rss+xml' }
      response = described_class.new(body: '', headers:, url: Html2rss::Url.from_absolute('https://example.com'))

      expect(response.content_type).to eq('application/rss+xml')
    end
  end

  describe '#content_type' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    it 'returns a string even for a nil header value or a missing header', :aggregate_failures do
      response = described_class.new(body: '', headers: { 'content-type' => nil },
                                     url: Html2rss::Url.from_absolute('https://example.com'))

      expect(response.content_type).to eq('')
      expect(build_response.call('', nil).content_type).to eq('')
    end
  end

  context 'with HTML decoding' do
    let(:headers) { { 'Content-Type' => 'text/html' } }
    let(:url) { Html2rss::Url.from_absolute('https://example.com') }

    describe '#decoded_html_body' do
      it 'decodes a double-quoted charset parameter' do
        response = described_class.new(
          body: "<p>Caff\xE8</p>".b, headers: { 'Content-Type' => 'text/html; charset="iso-8859-1"' }, url:
        )

        expect(response.parsed_body.at_css('p').text).to eq('Caffè')
      end

      it 'ignores a charset parameter the MIME type standard drops', :aggregate_failures do
        ["charset = 'iso-8859-1'", "charset='iso-8859-1'", 'charset =iso-8859-1'].each do |parameter|
          response = described_class.new(body: "<p>Caff\xE8</p>".b,
                                         headers: { 'Content-Type' => "text/html; #{parameter}" }, url:)

          expect(response.parsed_body.at_css('p').text).not_to eq('Caffè')
        end
      end

      it 'prefers the header charset over the meta charset' do
        response = described_class.new(
          body: "<meta charset=\"shift_jis\"><p>Caff\xE8</p>".b,
          headers: { 'Content-Type' => 'text/html; charset=iso-8859-1' }, url:
        )

        expect(response.parsed_body.at_css('p').text).to eq('Caffè')
      end

      it 'treats a nil body as an empty document' do
        expect(described_class.new(body: nil, headers:, url:).parsed_body.text).to eq('')
      end
    end

    describe 'WHATWG decoding precedence' do
      it 'ignores charset= in visible text: only a meta tag declares an encoding' do
        response = described_class.new(body: "charset=iso-8859-1 Caff\xE8".b, headers:, url:)

        expect(response.parsed_body.text).to eq('charset=iso-8859-1 Caff�')
      end

      it 'ignores a meta charset inside a comment' do
        response = described_class.new(body: "<!-- <meta charset=koi8-r> --><p>Caff\xC3\xA8</p>".b, headers:, url:)

        expect(response.parsed_body.at_css('p').text).to eq('Caffè')
      end

      it 'reads an unquoted uppercase meta label' do
        response = described_class.new(body: "<meta charset=WINDOWS-1252><p>\x93Caff\xE8\x94</p>".b, headers:, url:)

        expect(response.parsed_body.at_css('p').text).to eq('“Caffè”')
      end

      it 'lets a byte order mark override the declared charset' do
        response = described_class.new(
          body: "\xEF\xBB\xBF<meta charset=koi8-r><p>Caff\xC3\xA8</p>".b,
          headers: { 'Content-Type' => 'text/html; charset=windows-1252' }, url:
        )

        expect(response.parsed_body.at_css('p').text).to eq('Caffè')
      end

      it 'reads a meta charset inside the first 1024 bytes only', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        early = described_class.new(body: "<p>#{'x' * 990}</p><meta charset=latin1><p>Caff\xE8</p>".b, headers:, url:)
        late = described_class.new(
          body: "<p>#{'x' * 1000}</p><meta charset=latin1><p>Caff\xE8</p>".b, headers:, url:
        )

        expect(early.parsed_body.css('p').last.text).to eq('Caffè')
        expect(late.parsed_body.css('p').last.text).to eq('Caff�')
      end
    end

    describe '#utf8_charset?' do
      ['UTF-8', 'utf8', 'UTF_8', 'utf 8', 'Utf-8'].each do |charset|
        it "treats #{charset} as UTF-8 and scrubs invalid bytes" do
          response = described_class.new(
            body: "<p>ok \xFF</p>".b, headers: { 'Content-Type' => "text/html; charset=#{charset}" }, url:
          )

          expect(response.parsed_body.at_css('p').text).to eq('ok �')
        end
      end

      it 'does not treat other charsets as UTF-8' do
        response = described_class.new(
          body: "<p>\xE8</p>".b, headers: { 'Content-Type' => 'text/html; charset=iso-8859-1' }, url:
        )

        expect(response.parsed_body.at_css('p').text).to eq('è')
      end
    end

    describe '#html_encoding_for' do
      it 'scrubs when the charset is unknown' do
        response = described_class.new(
          body: "<p>\xFF</p>".b, headers: { 'Content-Type' => 'text/html; charset=bogus-charset' }, url:
        )

        expect(response.parsed_body.at_css('p').text).to eq('�')
      end
    end

    describe '#transcode_html' do
      it 'scrubs when the bytes are invalid for the declared charset' do
        response = described_class.new(
          body: "<p>\xFF\xFF</p>".b, headers: { 'Content-Type' => 'text/html; charset=shift_jis' }, url:
        )

        expect(response.parsed_body.at_css('p').text).to eq('��')
      end
    end

    describe '#utf8_scrub' do
      it 'keeps valid UTF-8 untouched and replaces invalid bytes without a charset', :aggregate_failures do
        valid = described_class.new(body: '<p>Caffè</p>', headers:, url:)
        invalid = described_class.new(body: "<p>a\xFFb</p>".b, headers:, url:)

        expect(valid.parsed_body.at_css('p').text).to eq('Caffè')
        expect(invalid.parsed_body.at_css('p').text).to eq('a�b')
      end
    end

    describe '#parsed_body' do
      it 'memoizes the parsed body' do
        response = described_class.new(body: '<p>x</p>', headers:, url:)

        expect(response.parsed_body).to equal(response.parsed_body)
      end

      it 'freezes parsed JSON with symbolized keys', :aggregate_failures do
        response = described_class.new(body: '{"a":{"b":1}}', headers: { 'Content-Type' => 'application/json' }, url:)

        expect(response.parsed_body).to eq(a: { b: 1 })
        expect(response.parsed_body).to be_frozen
      end

      it 'names the content type when it is unsupported' do
        response = described_class.new(body: 'x', headers: { 'Content-Type' => 'image/png' }, url:)

        expect { response.parsed_body }
          .to raise_error(Html2rss::RequestService::UnsupportedResponseContentType,
                          %r{Content-Type "image/png"})
      end
    end
  end

  describe '#url' do
    let(:body) { '' }
    let(:headers) { {} }

    it 'returns the request URL' do
      expect(instance.url.to_s).to eq('https://example.com/')
    end
  end

  describe '#captured_responses' do
    let(:body) { '' }
    let(:headers) { {} }

    it 'defaults to an empty frozen array', :aggregate_failures do
      expect(instance.captured_responses).to eq([])
      expect(instance.captured_responses).to be_frozen
    end

    it 'stores captured responses when provided', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      captured = [{ 'url' => 'https://api.example/items', 'body' => '[]' }]
      response = described_class.new(
        body: '',
        headers: {},
        url: Html2rss::Url.from_absolute('https://example.com'),
        captured_responses: captured
      )

      expect(response.captured_responses).to eq(captured)
      expect(response.captured_responses).to be_frozen
    end
  end

  describe '#replica' do
    let(:original) do
      described_class.new(
        body: '<p>x</p>', headers: { 'Content-Type' => 'text/html' }, status: 200,
        url: Html2rss::Url.from_absolute('https://example.com'),
        transport_meta: { 'k' => 1 }, captured_responses: [{ 'u' => 2 }], cookies: { 'a' => 'b' }, redirects: 2
      )
    end

    it 'copies every field' do
      fields = %i[body headers status url transport_meta captured_responses cookies redirects]
      copy = original.replica

      expect(fields.map { |field| copy.public_send(field) }).to eq(fields.map { |field| original.public_send(field) })
    end

    it 'carries cache_age unless overridden', :aggregate_failures do
      aged = original.replica(cache_age: 9)

      expect(original.cache_age).to be_nil
      expect([aged.cache_age, aged.replica.cache_age, aged.replica(cache_age: 1).cache_age]).to eq([9, 9, 1])
    end

    it 'counts no redirects unless the transport reports them' do
      expect(described_class.new(body: '', url: Html2rss::Url.from_absolute('https://example.com')).redirects).to eq(0)
    end

    it 'does not share the body string with the original' do
      expect(original.replica.body).not_to be(original.body)
    end

    it 'shares no parsed document with the original' do
      expect(original.replica.parsed_body).not_to be(original.parsed_body)
    end
  end

  describe '#base_url' do
    subject(:base_url) do
      described_class.new(
        body:, headers: { 'content-type' => content_type },
        url: Html2rss::Url.from_absolute('https://example.com/en/list/?page=2')
      ).base_url.to_s
    end

    let(:content_type) { 'text/html' }
    let(:body) { "<html><head>#{head}</head><body><a href=\"files/a.pdf\">A</a></body></html>" }
    let(:page) { 'https://example.com/en/list/?page=2' }

    {
      'no base element' => ['', nil],
      'an absolute href' => ['<base href="https://example.com/docs/">', 'https://example.com/docs/'],
      'a root-relative href' => ['<base href="/">', 'https://example.com/'],
      'a relative href (against the page URL)' => ['<base href="assets/">', 'https://example.com/en/list/assets/'],
      'a protocol-relative href' => ['<base href="//cdn.example.com/x/">', 'https://cdn.example.com/x/'],
      'an empty href' => ['<base href="">', nil],
      'a base without href' => ['<base target="_blank">', nil],
      'a javascript: href' => ['<base href="javascript:void(0)">', nil],
      'a data: href' => ['<base href="data:text/html,x">', nil],
      'an ftp: href' => ['<base href="ftp://example.com/pub/">', nil],
      'several bases (the first with an href wins)' =>
        ['<base target="_blank"><base href="/first/"><base href="/second/">', 'https://example.com/first/'],
      'several bases (an unusable first one is not skipped)' =>
        ['<base href="javascript:x"><base href="/second/">', nil],
      'a base inside template' => ['<template><base href="https://t.example.net/"></template>', nil],
      'a base inside a body noscript' =>
        ['</head><body><noscript><base href="https://n.example.net/"></noscript>', nil],
      # The HTML Standard closes a head noscript before a base, so the base is a head child.
      'a base after a head noscript opens' =>
        ['<noscript><base href="https://n.example.net/"></noscript>', 'https://n.example.net/'],
      'a base inside iframe' => ['<iframe><base href="https://i.example.net/"></iframe>', nil],
      'a base inside textarea' => ['<textarea><base href="https://ta.example.net/"></textarea>', nil],
      'a base inside title' => ['<title><base href="https://ti.example.net/"></title>', nil],
      'a base inside svg' => ['<svg><base href="https://svg.example.net/"/></svg>', nil],
      'an inert base before a real one' =>
        ['<template><base href="https://t.example.net/"></template><base href="/real/">', 'https://example.com/real/']
    }.each do |label, (markup, expected)|
      context "with #{label}" do
        let(:head) { markup }

        it 'resolves as the browser does' do
          expect(base_url).to eq(expected || page)
        end
      end
    end

    context 'when the body is not HTML' do
      let(:content_type) { 'application/json' }
      let(:body) { '{"head":"<base href=\"/\">"}' }

      it 'is the response URL' do
        expect(base_url).to eq('https://example.com/en/list/?page=2')
      end
    end

    context 'when asked twice' do
      let(:head) { '<base href="/">' }

      it 'computes it once' do
        response = described_class.new(body:, headers: { 'content-type' => 'text/html' },
                                       url: Html2rss::Url.from_absolute('https://example.com/en/'))
        first = response.base_url
        expect(response.base_url).to be(first)
      end
    end
  end

  describe '.redacted_endpoint' do
    it 'keeps only scheme, host, and path', :aggregate_failures do
      entry = { 'url' => 'https://user:pass@api.example.com/v1/articles?token=secret#frag' }

      expect(described_class.redacted_endpoint(entry)).to eq('https://api.example.com/v1/articles')
    end

    it 'joins host and path with one slash', :aggregate_failures do
      expect(described_class.redacted_endpoint({ 'url' => 'ftp://example.com/x' })).to eq('ftp://example.com/x')
      expect(described_class.redacted_endpoint({ 'url' => 'https://example.com' })).to eq('https://example.com')
      expect(described_class.redacted_endpoint({ 'url' => 'https://example.com/' })).to eq('https://example.com/')
    end

    it 'accepts symbol-keyed entries' do
      expect(described_class.redacted_endpoint({ url: 'https://api.example.com/feed?a=1' }))
        .to eq('https://api.example.com/feed')
    end

    it 'returns nil without a URL, scheme, or host', :aggregate_failures do
      expect(described_class.redacted_endpoint({})).to be_nil
      expect(described_class.redacted_endpoint({ 'url' => '/relative/path?x=1' })).to be_nil
      expect(described_class.redacted_endpoint({ 'url' => 'http://[bad' })).to be_nil
      expect(described_class.redacted_endpoint({ 'url' => 'mailto:a@example.com' })).to be_nil
      expect(described_class.redacted_endpoint({ 'url' => '//api.example.com/feed' })).to be_nil
    end

    it 'stringifies a Symbol URL' do
      expect(described_class.redacted_endpoint({ url: :'https://api.example.com/feed' })).to eq('https://api.example.com/feed')
    end

    it 'accepts a URI object' do
      expect(described_class.redacted_endpoint({ url: URI.parse('https://api.example.com/feed?a=1') }))
        .to eq('https://api.example.com/feed')
    end
  end
end
