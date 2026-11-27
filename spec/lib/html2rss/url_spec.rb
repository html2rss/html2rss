# frozen_string_literal: true

require 'ipaddr'

RSpec.describe Html2rss::Url do
  describe '.from_relative normalization' do
    let(:uri) { Addressable::URI.parse(href) }

    before do
      allow(uri).to receive(:normalize).and_call_original
      allow(Addressable::URI).to receive(:parse).and_call_original
      allow(Addressable::URI).to receive(:parse).with(href).and_return(uri)
    end

    context 'when the URL is already in normal form' do
      let(:href) { 'https://example.com/a/b?x=1' }

      it 'keeps it as parsed', :aggregate_failures do
        expect(described_class.from_relative(href, 'https://example.com').to_s).to eq(href)
        expect(uri).not_to have_received(:normalize)
      end
    end

    context 'when normalization would change the URL' do
      let(:href) { 'HTTPS://Example.com:443/a/./b' }

      it 'normalizes it', :aggregate_failures do
        expect(described_class.from_relative(href, 'https://example.com').to_s).to eq('https://example.com/a/b')
        expect(uri).to have_received(:normalize).once
      end
    end
  end

  describe '.from_relative normalization skip' do
    let(:normalized) do
      ->(ref, base) { Addressable::URI.parse(base).join(Addressable::URI.parse(ref)).normalize.to_s }
    end
    let(:edge_refs) do
      %w[
        / /a /a/ //a /a//b /a/./b /a/../b /./a /a/. /a/.. /.x /a.b /a..b /a%2fb /A%7e /a%20b /~u /a;b /a@b
        /a?b=1&a=2 /a? /a?a=%41 /a?a=b+c /a?x=1/../y /a#frag /a?q=1#f /A/B?C=D
        HTTP://EXAMPLE.com/a http://example.com:80/a http://example.com:8080/a https://example.com:443/a
        http://user@example.com/a http://example.com http://example.com? https://EXAMPLE.com/Path
        http://xn--bcher-kva.de/a http://b%C3%BCcher.de/a http://bücher.de/a http://example.com./a
        http://a..b.com/a http://127.0.0.1/a http://[::1]/a //cdn.example.org/x.js a/b ../a ./a ?q=1 #top
        https://example.com/é https://example.com/a?é=1
      ]
    end

    let(:fixture_refs) do
      Dir['spec/fixtures/**/*.html'].flat_map do |file|
        Nokogiri::HTML(File.read(file)).css('a[href], img[src]').filter_map { _1['href'] || _1['src'] }
      end.uniq
    end
    let(:bases) { ['https://example.com/dir/page', 'http://Example.com:80/x/'] }
    let(:comparisons) do
      (edge_refs + fixture_refs).product(bases).filter_map do |ref, base|
        [ref, base, normalized.call(ref.strip, base), described_class.from_relative(ref, base).to_s]
      rescue Addressable::URI::InvalidURIError, Html2rss::InvalidUrl
        nil
      end
    end

    it 'matches join-then-normalize for edge references and every anchor of the HTML fixtures', :aggregate_failures do
      expect(comparisons.size).to be > 1000
      expect(comparisons.reject { |_ref, _base, expected, actual| expected == actual }).to eq([])
    end
  end

  describe '.from_relative' do
    let(:base_url) { 'https://example.com' }
    let(:attempt) do
      lambda do |&build|
        build.call
      rescue Html2rss::InvalidUrl => error
        error
      end
    end

    it 'resolves any reference against an absolute base to an absolute Url or InvalidUrl', :property do
      forall(TextGenerators.any_text) do |text|
        outcome = attempt.call { described_class.from_relative(text, 'https://example.com/a/b/') }
        expect(outcome).to be_a(Html2rss::InvalidUrl).or be_absolute
      end
    end

    {
      '/sprite.svg#play' => 'https://example.com/sprite.svg#play',
      '/search?q=term' => 'https://example.com/search?q=term'
    }.each_pair do |relative_url, expected_absolute|
      it "resolves #{relative_url} to #{expected_absolute}" do
        url = described_class.from_relative(relative_url, base_url)
        expect(url.to_s).to eq(expected_absolute)
      end
    end

    it 'raises InvalidUrl for text that is not valid UTF-8' do
      expect { described_class.from_relative("/a\x80", base_url) }.to raise_error(Html2rss::InvalidUrl)
    end

    it 'raises InvalidUrl for malformed URLs' do
      expect { described_class.from_relative('http://example .com', base_url) }
        .to raise_error(Html2rss::InvalidUrl, 'URL could not be parsed')
    end

    it 'resolves against an already-parsed Html2rss::Url without changing the result' do
      parsed_base = described_class.from_absolute('https://example.com/section/')

      expect(described_class.from_relative('../item', parsed_base).to_s)
        .to eq(described_class.from_relative('../item', 'https://example.com/section/').to_s)
    end

    it 'strips whitespace and keeps an absolute URL instead of joining it to the base' do
      absolute = described_class.new(Addressable::URI.parse('HTTP://Example.COM/a/../b').normalize)
      resolved = described_class.from_relative('  HTTP://Example.COM/a/../b  ', 'https://example.com/base/')

      expect(resolved).to eq(absolute)
    end

    it 'resolves a Url passed as the relative input' do
      relative = described_class.from_absolute('https://other.example/a')

      expect(described_class.from_relative(relative, 'https://example.com/base/').to_s)
        .to eq('https://other.example/a')
    end

    it 'normalizes the scheme and host of the base while joining' do
      expect(described_class.from_relative('item', 'HTTPS://Example.COM/dir/').to_s)
        .to eq('https://example.com/dir/item')
    end

    {
      ['docs\\a.pdf', 'https://example.com/x/'] => 'https://example.com/x/docs/a.pdf',
      ['  ..\\a.pdf', 'http://example.com/x/y/'] => 'http://example.com/x/a.pdf',
      ['\\a', 'https://example.com/x/'] => 'https://example.com/a',
      ['\\\\example.net\\a', 'https://example.com/'] => 'https://example.net/a',
      ['a\\b?q=x\\y#f\\g', 'HTTPS://example.com/'] => 'https://example.com/a/b?q=x%5Cy#f%5Cg'
    }.each_pair do |(ref, base), expected|
      it "resolves #{ref.inspect} against #{base} to #{expected}" do
        expect(described_class.from_relative(ref, base).to_s).to eq(expected)
      end
    end

    it 'keeps an absolute reference without consulting an unparseable base' do
      expect(described_class.from_relative('https://example.net/a', 'http://exa mple').to_s)
        .to eq('https://example.net/a')
    end

    it 'strips trailing whitespace from a relative query' do
      expect(described_class.from_relative('/news?page=2  ', 'https://example.com/').to_s)
        .to eq('https://example.com/news?page=2')
    end

    it 'strips trailing whitespace around a backslash path' do
      expect(described_class.from_relative(' docs\\a.pdf  ', 'https://example.com/x/').to_s)
        .to eq('https://example.com/x/docs/a.pdf')
    end
  end

  describe 'backslashes (WHATWG: path separators in http(s) URLs)' do
    {
      'https://example.com/files\\decisions\\a.pdf' => 'https://example.com/files/decisions/a.pdf',
      'http://example.com\\a' => 'http://example.com/a',
      'https:\\\\example.com\\a' => 'https://example.com/a',
      'https:/\\example.com/a' => 'https://example.com/a',
      'https://example.com/a\\b?q=x\\y#f\\g' => 'https://example.com/a/b?q=x%5Cy#f%5Cg',
      'https://example.com/a?x=1\\2' => 'https://example.com/a?x=1%5C2',
      'https://example.com/a#x\\y' => 'https://example.com/a#x%5Cy'
    }.each_pair do |raw, expected|
      it "reads #{raw.inspect} as #{expected}", :aggregate_failures do
        expect(described_class.from_absolute(raw).to_s).to eq(expected)
        expect(described_class.from_relative(raw, 'https://example.net/').to_s).to eq(expected)
      end
    end

    it 'reads a scheme-less reference with a backslash against a base without a scheme' do
      expect(described_class.from_relative('files\\a.pdf',
                                           'example.net/base/').to_s).to eq('example.net/base/files%5Ca.pdf')
    end

    it 'keeps the authority host when a backslash precedes an @ (no host smuggling)', :aggregate_failures do
      url = described_class.from_absolute('https://example.com\\@evil.example/')

      expect(url.host).to eq('example.com')
      expect(url.to_s).to eq('https://example.com/@evil.example/')
      expect(described_class.resolve_web('\\\\example.com\\@evil.example/', 'https://example.net/').host)
        .to eq('example.com')
    end

    it 'leaves non-http(s) URLs untouched', :aggregate_failures do
      expect(described_class.from_absolute('ftp://example.com/a\\b').to_s).to eq('ftp://example.com/a%5Cb')
      expect(described_class.from_relative('a\\b', 'ftp://example.com/x/').to_s).to eq('ftp://example.com/x/a%5Cb')
      expect(described_class.sanitize('mailto:a\\b@example.com').to_s).to eq('mailto:a%5Cb@example.com')
    end
  end

  describe '.sanitize' do
    # Without mailto:, whose query-only form ("mailto:?") normalizes to a bare "mailto:" that sanitize rejects.
    it 'yields a Url or nil, never a core error, and is idempotent', :property do
      forall(TextGenerators.any_text(exclude: ['mailto:'])) do |text|
        url = described_class.sanitize(text)
        expect(described_class.sanitize(url&.to_s)).to eq(url)
      end
    end

    it 'is nil when the URL cannot be parsed' do
      expect(described_class.sanitize('http://x:y:z/a')).to be_nil
    end

    it 'is nil for text that is not valid UTF-8' do
      expect(described_class.sanitize("http://example.com/\x80")).to be_nil
    end

    it 'is nil when the authority has a stray colon after the port' do
      expect(described_class.sanitize('http://example.com:80:')).to be_nil
    end

    it 'is nil when a percent-escaped host decodes to invalid UTF-8' do
      expect(described_class.sanitize('http://%999.1.1.1./')).to be_nil
    end

    it 'is nil when the host is invalid' do
      expect(described_class.sanitize('see http://[bad/x now')).to be_nil
    end

    it 'is nil for an http(s) URL without a host, and keeps host-less mailto', :aggregate_failures do
      expect(described_class.sanitize('see http:///a.jpg now')).to be_nil
      expect(described_class.sanitize('https:\\\\/a.jpg')).to be_nil
      expect(described_class.sanitize('mailto:a@example.com').to_s).to eq('mailto:a@example.com')
      expect(described_class.sanitize('http:/a.jpg or http://example.com/a.jpg').to_s).to eq('http://example.com/a.jpg')
    end

    {
      nil => nil,
      ' ' => nil,
      'http://example.com/ ' => 'http://example.com/',
      'http://ex.example/page?sc=345s#abc' => 'http://ex.example/page?sc=345s#abc',
      'https://example.com/sprite.svg#play' => 'https://example.com/sprite.svg#play',
      'mailto:bogus@void.space' => 'mailto:bogus@void.space',
      'http://übermedien.example' => 'http://xn--bermedien-p9a.example/',
      'http://www.詹姆斯.example/' => 'http://www.xn--8ws00zhy3a.example/',
      ',https://wurstfing.example:4711' => 'https://wurstfing.example:4711/',
      'feed:https://h2r.example.com/auto_source/aHR123' => 'https://h2r.example.com/auto_source/aHR123',
      'https://[2001:470:30:84:e276:63ff:fe72:3900]/blog/' => 'https://[2001:470:30:84:e276:63ff:fe72:3900]/blog/',
      'ftp://example.com/file' => 'ftp://example.com/file',
      'https:\\\\example.com\\a?q=x\\y' => 'https://example.com/a?q=x%5Cy',
      'https:/\\example.com\\a' => 'https://example.com/a',
      'https:/example.com/a' => nil,
      'mailto://user@example.com' => 'mailto://user@example.com'
    }.each_pair do |raw_url, expected|
      it "sanitizes #{raw_url.inspect} to #{expected.inspect}" do
        result = described_class.sanitize(raw_url)
        expect(result&.to_s).to eq(expected)
      end
    end

    it 'returns a Url when the string contains an ftp URL' do
      expect(described_class.sanitize('ftp://example.com/file'))
        .to eq(described_class.from_absolute('ftp://example.com/file'))
    end
  end

  describe '#initialize' do
    describe 'host validation' do
      {
        'a Unicode IDN' => ['http://bücher.example/a', 'xn--bcher-kva.example'],
        'a punycode IDN' => ['http://xn--bcher-kva.example/a', 'xn--bcher-kva.example'],
        'localhost' => ['http://localhost/a', 'localhost'],
        'an IPv4 literal' => ['http://1.2.3.4/a', '1.2.3.4'],
        'a bracketed IPv6 literal' => ['http://[::1]/a', '[::1]'],
        'a trailing dot' => ['http://example.com./a', 'example.com'],
        'an underscore label' => ['http://a_b.example.com/a', 'a_b.example.com'],
        'a 253 character host' => ["http://#{[('a' * 63), ('a' * 63), ('a' * 63), ('a' * 61)].join('.')}/a",
                                   [('a' * 63), ('a' * 63), ('a' * 63), ('a' * 61)].join('.')],
        'a 63 character label' => ["http://#{'a' * 63}.example/a", "#{'a' * 63}.example"]
      }.each do |name, (raw, host)|
        it "accepts #{name}" do
          expect(described_class.from_absolute(raw).host).to eq(host)
        end
      end

      {
        'an unclosed bracket' => 'http://[bad/2026/11/20/a',
        'an unbalanced closing bracket' => 'http://a]/a',
        'trailing text after an IPv6 literal' => 'http://[::1]x/a',
        'an IPv6 literal that does not parse' => 'http://[1:2]/a',
        'an IPv4 octet with a leading zero' => 'http://01.2.3.4/a',
        'an octal-looking IPv4 literal' => 'http://0177.0.0.1/a',
        'a bracketed IPv4 literal' => 'http://[1.2.3.4]/a',
        'an empty label' => 'http://a..b/a',
        'a trailing empty label' => 'http://a../a',
        'a leading dot' => 'http://.example.com/a',
        'an encoded space' => 'http://a%20b.example/a',
        'an encoded control character' => 'http://exa%00mple.com/a',
        'a leading hyphen' => 'http://-a.example/a',
        'a trailing hyphen' => 'http://a-.example/a',
        'a 64 character label' => "http://#{'a' * 64}.example/a",
        'a host longer than 253 characters' => "http://#{(['a' * 60] * 5).join('.')}.example/a",
        'an out-of-range IPv4 literal' => 'http://999.1.1.1/a',
        'a numeric last label' => 'http://example.123/a',
        'an unsafe character' => 'http://a!b.example/a',
        'a space' => 'http://a b.example/a',
        'a control character' => "http://a\u0001b.example/a"
      }.each do |name, raw|
        it "rejects #{name}" do
          expect { described_class.from_absolute(raw) }.to raise_error(Html2rss::InvalidUrl)
        end
      end

      # The host check is the RFC 4291 text form IPAddr reads, except that Url rejects a zone id and a prefix length.
      let(:url_accepts) do
        lambda do |text|
          described_class.new(Addressable::URI.parse('http://x/a').tap { _1.host = "[#{text}]" })
          true
        rescue described_class::InvalidUrlError, Addressable::URI::InvalidURIError
          false
        end
      end
      let(:ipaddr_accepts) do
        lambda do |text|
          IPAddr.new("[#{text}]", Socket::AF_INET6)
          true
        rescue IPAddr::Error
          false
        end
      end

      [
        '::', '::1', '1::', '1:2:3:4:5:6:7:8', '1:2:3:4:5:6:7::', '1:2:3:4:5:6:7:8:9', '1:2:3:4:5:6:7:8::',
        '1::2::3', ':::', ':1::', '12345::', '::ffff:1.2.3.4', '1:2:3:4:5:6:1.2.3.4', '1:2:3:4:5:6:7:1.2.3.4',
        '::01.2.3.4', '::1.2.3.4.5', '1.2.3.4', 'fe80::1%eth0', '::1/64', '', 'garbage', '::g'
      ].each do |text|
        it "reads the bracketed host [#{text}] as IPAddr does" do
          expect(url_accepts.call(text)).to eq(ipaddr_accepts.call(text) && !text.match?(%r{[%/]}))
        end
      end

      %w[[::1 ::1] ::1].each do |host|
        it "rejects #{host} without both brackets" do
          uri = Addressable::URI.parse('http://x/a').tap { _1.host = host }

          expect { described_class.new(uri) }.to raise_error(described_class::InvalidUrlError)
        end
      end

      it 'rejects a malformed host resolved from a relative reference' do
        expect { described_class.from_relative('http://[bad/x', 'https://example.com/') }
          .to raise_error(Html2rss::InvalidUrl)
      end

      it 'rejects a malformed host on direct construction' do
        expect { described_class.new(Addressable::URI.parse('http://-bad/x')) }
          .to raise_error(Html2rss::InvalidUrl, 'URL host is invalid')
      end

      it 'accepts an unnormalized Unicode host on direct construction' do
        expect { described_class.new(Addressable::URI.parse('http://bücher.example/a')) }.not_to raise_error
      end

      it 'rejects a bracketed host that is not an IPv6 address on direct construction' do
        uri = Addressable::URI.parse('http://x/a').tap { _1.host = '[v1.x]' }

        expect { described_class.new(uri) }.to raise_error(Html2rss::InvalidUrl)
      end

      it 'keeps a hostless URL valid' do
        expect(described_class.from_relative('/a/b', 'https://example.com/').to_s).to eq('https://example.com/a/b')
      end
    end
  end

  describe '.from_absolute' do
    let(:attempt) do
      lambda do |&build|
        build.call
      rescue Html2rss::InvalidUrl => error
        error
      end
    end

    it 'yields an absolute Url or InvalidUrl, never a core error, and is idempotent', :property do
      forall(TextGenerators.any_text) do |text|
        url = attempt.call { described_class.from_absolute(text) }
        next if url.is_a?(Html2rss::InvalidUrl)

        expect(described_class.from_absolute(url.to_s)).to eq(url)
      end
    end

    it 'parses an absolute URL string' do
      expect(described_class.from_absolute('https://example.com/path').to_s).to eq('https://example.com/path')
    end

    it 'returns Url instances unchanged' do
      url = described_class.from_absolute('https://example.com/path')

      expect(described_class.from_absolute(url)).to equal(url)
    end

    it 'rejects relative URLs' do
      expect do
        described_class.from_absolute('/path')
      end.to raise_error(Html2rss::InvalidUrl, 'URL must be absolute')
    end

    it 'strips surrounding whitespace' do
      expect(described_class.from_absolute('  https://example.com/a  ').to_s).to eq('https://example.com/a')
    end

    it 'normalizes scheme, host, and dot segments' do
      expect(described_class.from_absolute('HTTPS://Example.COM/a/../b').to_s).to eq('https://example.com/b')
    end

    it 'rejects an unparsable URL' do
      expect { described_class.from_absolute('http://example .com') }
        .to raise_error(Html2rss::InvalidUrl, 'URL must be absolute')
    end

    it 'coerces non-string input with to_s' do
      expect { described_class.from_absolute(1) }.to raise_error(Html2rss::InvalidUrl, 'URL must be absolute')
    end

    it 'returns a subclass instance unchanged' do
      child = Class.new(described_class).from_absolute('https://example.com/a')

      expect(described_class.from_absolute(child)).to equal(child)
    end
  end

  describe '#channel_titleized' do
    {
      'http://www.example.com' => 'www.example.com',
      'http://www.example.com/foobar' => 'www.example.com: Foobar',
      'http://www.example.com/foobar/baz' => 'www.example.com: Foobar Baz',
      'http://www.example.com/foo%20bar' => 'www.example.com: Foo bar'
    }.each_pair do |url_string, expected|
      it "channel titleizes #{url_string} to #{expected}" do
        url = described_class.from_absolute(url_string)
        expect(url.channel_titleized).to eq(expected)
      end
    end
  end

  describe '#query_values' do
    it 'returns parsed query values as a string-keyed hash' do
      url = described_class.from_absolute('https://example.com/index.php?rest_route=%2F&per_page=100')

      expect(url.query_values).to eq('rest_route' => '/', 'per_page' => '100')
    end

    it 'returns an empty hash when the url has no query string' do
      url = described_class.from_absolute('https://example.com/index.php')

      expect(url.query_values).to eq({})
    end
  end

  describe '#path_segments' do
    it 'returns normalized non-empty path segments' do
      url = described_class.from_absolute('https://example.com/wp-json/wp/v2/posts/')

      expect(url.path_segments).to eq(%w[wp-json wp v2 posts])
    end

    it 'returns an empty array for the root path' do
      url = described_class.from_absolute('https://example.com/')

      expect(url.path_segments).to eq([])
    end
  end

  describe '#decoded_path_segments' do
    it 'percent-decodes, scrubs and NFC-normalizes each segment', :aggregate_failures do
      url = described_class.from_absolute('https://example.com/%E6%97%A5%E6%9C%AC/e%CC%81/a%2Fb/%FF')

      expect(url.decoded_path_segments).to eq(['日本', "\u00e9", 'a/b', "\uFFFD"])
      expect(url.decoded_path_segments.map(&:encoding).uniq).to eq([Encoding::UTF_8])
    end

    it 'returns an empty array for the root path' do
      expect(described_class.from_absolute('https://example.com/').decoded_path_segments).to eq([])
    end
  end

  describe '#with_path' do
    it 'returns a new url with the provided path' do
      url = described_class.from_absolute('https://example.com/wp-json?lang=de')

      expect(url.with_path('/wp-json/').to_s).to eq('https://example.com/wp-json/?lang=de')
    end

    it 'normalizes a replacement path' do
      url = described_class.from_absolute('https://example.com/old?x=1')

      expect(url.with_path('/a/../b')).to eq(described_class.from_absolute('https://example.com/b?x=1'))
    end

    it 'does not mutate the original url' do
      url = described_class.from_absolute('https://example.com/wp-json')

      url.with_path('/wp-json/')

      expect(url.to_s).to eq('https://example.com/wp-json')
    end
  end

  describe '#without_fragment' do
    it 'returns a copy without the fragment' do
      url = described_class.from_absolute('https://example.com/news?q=1#section')

      expect(url.without_fragment.to_s).to eq('https://example.com/news?q=1')
    end

    it 'returns self when there is no fragment' do
      url = described_class.from_absolute('https://example.com/news')

      expect(url.without_fragment).to equal(url)
    end

    it 'normalizes when dropping a fragment from an absolute URL built by from_relative' do
      url = described_class.from_relative('HTTP://Example.COM/a/../b#top', 'https://example.com/')

      expect(url.without_fragment).to eq(described_class.from_absolute('http://example.com/b'))
    end

    it 'does not mutate the original url' do
      url = described_class.from_absolute('https://example.com/news#top')

      url.without_fragment

      expect(url.to_s).to eq('https://example.com/news#top')
    end
  end

  describe '#same_document?' do
    it 'matches paths that differ only by a trailing slash', :aggregate_failures do
      bare = described_class.from_absolute('https://example.com/blog')
      slash = described_class.from_absolute('https://example.com/blog/')

      expect(bare).to be_same_document(slash)
      expect(bare).not_to eq(slash)
    end

    it 'ignores fragments when comparing document identity' do
      with_fragment = described_class.from_absolute('https://example.com/blog#top')
      with_slash = described_class.from_absolute('https://example.com/blog/')

      expect(with_fragment).to be_same_document(with_slash)
    end

    it 'requires matching query strings' do
      left = described_class.from_absolute('https://example.com/a?x=1')
      right = described_class.from_absolute('https://example.com/a?x=2')

      expect(left).not_to be_same_document(right)
    end

    it 'returns false for non-Url arguments' do
      url = described_class.from_absolute('https://example.com/blog')

      expect(url.same_document?('https://example.com/blog')).to be false
    end

    it 'requires the same scheme' do
      page = described_class.from_absolute('https://example.com/blog')

      expect(page).not_to be_same_document(described_class.from_absolute('http://example.com/blog'))
    end

    it 'requires the same host' do
      page = described_class.from_absolute('https://example.com/blog')

      expect(page).not_to be_same_document(described_class.from_absolute('https://other.example/blog'))
    end

    it 'requires the same path' do
      page = described_class.from_absolute('https://example.com/blog')

      expect(page).not_to be_same_document(described_class.from_absolute('https://example.com/news'))
    end

    it 'treats a subclass instance as the same document' do
      page = described_class.from_absolute('https://example.com/blog')
      child = Class.new(described_class).from_absolute('https://example.com/blog/')

      expect(page).to be_same_document(child)
    end

    it 'is public while the identity key stays private', :aggregate_failures do
      url = described_class.from_absolute('https://example.com/a')

      expect(url).not_to respond_to(:document_identity)
      expect(url).to be_same_document(described_class.from_absolute('https://example.com/a/#top'))
    end

    it 'differs by scheme, authority, path, and query', :aggregate_failures do
      url = described_class.from_absolute('https://example.com/a?x=1')

      %w[http://example.com/a?x=1 https://example.com:8443/a?x=1 https://example.com/b?x=1
         https://example.com/a?x=2].each do |other|
        expect(url).not_to be_same_document(described_class.from_absolute(other))
      end
    end
  end

  describe '#same_article?' do
    let(:same) do
      lambda { |left, right|
        described_class.from_absolute(left).same_article?(described_class.from_absolute(right))
      }
    end

    it 'matches across hosts and trailing slashes', :aggregate_failures do
      expect(same.call('https://example.com/a1/', 'https://other.example.net/a1')).to be(true)
      expect(same.call('https://example.com/a1', 'https://other.example.net/a1/')).to be(true)
      expect(same.call('https://example.com/a1', 'https://example.com/a2')).to be(false)
    end

    it 'ignores params only one side carries, in either direction', :aggregate_failures do
      expect(same.call('https://example.com/a1', 'https://example.com/a1?wt_mc=feed7')).to be(true)
      expect(same.call('https://example.com/a1?pos=top', 'https://example.com/a1')).to be(true)
      expect(same.call('https://example.com/a?id=1', 'https://example.com/a?id=1&wt_mc=feed7')).to be(true)
      expect(same.call('https://example.com/a?id=1&pos=top', 'https://example.com/a?id=1')).to be(true)
    end

    it 'keeps a differing significant param apart', :aggregate_failures do
      expect(same.call('https://example.com/a?id=1', 'https://example.com/a?id=7')).to be(false)
      expect(same.call('https://example.com/a?id=1&pos=top', 'https://example.com/a?id=1&wt_mc=feed7')).to be(false)
    end
  end

  describe '#article_identity' do
    let(:identity) { ->(raw) { described_class.from_absolute(raw).article_identity } }

    %w[
      http://example.com/a https://example.com:443/a https://example.com/a/ https://example.com/a#top
      https://example.com/a?utm_source=x&utm_medium=y https://example.com/a?fbclid=1 https://example.com/a?gclid=1
      https://example.com/a?msclkid=1 https://example.com/a?mc_cid=1&mc_eid=2 https://example.com/a?ref=feed
      https://example.com/a?ref_src=tw https://example.com/a?UTM_Source=x
    ].each do |other|
      it "ignores the difference of #{other}" do
        expect(identity[other]).to eq(identity['https://example.com/a'])
      end
    end

    %w[
      https://other.example.com/a https://example.com:8443/a https://example.com/b https://example.com/a?id=1
      https://example.com/a?refx=1 https://example.com/a?xutm_source=1 https://example.com/a?utm
    ].each do |other|
      it "keeps #{other} distinct" do
        expect(identity[other]).not_to eq(identity['https://example.com/a'])
      end
    end

    it 'keeps meaningful query params significant', :aggregate_failures do
      expect(identity['https://example.com/a?id=1']).not_to eq(identity['https://example.com/a?id=2'])
      expect(identity['https://example.com/a?id=1']).to eq(identity['https://example.com/a?utm_term=t&id=1'])
      expect(identity['https://example.com/a?a=1&b=2']).not_to eq(identity['https://example.com/a?a=1'])
    end

    it 'ignores query param order', :aggregate_failures do
      expect(identity['https://example.com/a?a=1&b=2']).to eq(identity['https://example.com/a?b=2&a=1'])
      expect(identity['https://example.com/a?b=2&utm_term=t&a=1']).to eq(identity['https://example.com/a?a=1&b=2'])
    end
  end

  describe '#article_identity with ignoring' do
    let(:from) { ->(raw) { described_class.from_absolute(raw) } }
    let(:ignoring) { Set['pos'] }

    it 'leaves out the named params and keeps the others significant', :aggregate_failures do
      top = from['https://example.com/a?pos=top&id=1']

      expect(top.article_identity(ignoring:)).to eq(from['https://example.com/a?id=1&pos=latest'].article_identity(ignoring:))
      expect(top.article_identity(ignoring:)).not_to eq(from['https://example.com/a?id=2&pos=top'].article_identity(ignoring:))
      expect(top.article_identity(ignoring:)).to eq(from['https://example.com/a?utm_term=t&id=1'].article_identity)
    end

    it 'is the location and the sorted params', :aggregate_failures do
      expect(from['https://example.com/a/?b=2&utm_term=t&a=1#top'].article_identity)
        .to eq(['example.com', nil, '/a', %w[a=1 b=2]])
      expect(from['https://example.com/a'].article_identity).to eq(['example.com', nil, '/a', []])
    end

    it 'keeps the named params significant without ignoring' do
      expect(from['https://example.com/a?pos=top'].article_identity)
        .not_to eq(from['https://example.com/a?pos=latest'].article_identity)
    end
  end

  describe '#article_location' do
    it 'is host, port, and slash-stripped path, whatever the query', :aggregate_failures do
      expect(described_class.from_absolute('https://example.com/a/?id=1#top').article_location)
        .to eq(['example.com', nil, '/a'])
      expect(described_class.from_absolute('https://example.com:8443/a').article_location)
        .to eq(['example.com', 8443, '/a'])
    end
  end

  describe '#article_params' do
    it 'is the sorted non-tracking pairs less the ignored names', :aggregate_failures do
      url = described_class.from_absolute('https://example.com/a?b=2&utm_term=t&pos=top&a=1')

      expect(url.article_params).to eq(%w[a=1 b=2 pos=top])
      expect(url.article_params(ignoring: Set['pos'])).to eq(%w[a=1 b=2])
    end

    it 'is one shared empty list without a query', :aggregate_failures do
      plain = described_class.from_absolute('https://example.com/a')

      expect(plain.article_params).to be_empty
      expect(plain.article_params).to equal(described_class.from_absolute('https://example.com/b').article_params)
    end
  end

  describe '#without_params' do
    it 'removes the named params and keeps the others in order', :aggregate_failures do
      url = described_class.from_absolute('https://example.com/a?pos=top&id=7&utm_source=x&slot=2#top')

      expect(url.without_params(Set['pos', 'slot']).to_s).to eq('https://example.com/a?id=7&utm_source=x#top')
      expect(described_class.from_absolute('https://example.com/a?pos=top').without_params(Set['pos']).to_s)
        .to eq('https://example.com/a')
    end

    it 'returns the same URL when it carries none of them', :aggregate_failures do
      url = described_class.from_absolute('https://example.com/a?id=2')

      expect(url.without_params(Set['pos'])).to equal(url)
      expect(url.without_params(Set.new)).to equal(url)
    end
  end

  describe '#without_tracking_params' do
    it 'removes tracking params and keeps the others in order', :aggregate_failures do
      url = described_class.from_absolute('https://example.com/a?utm_source=x&id=7&fbclid=1&b=2#top')

      expect(url.without_tracking_params).to eq(described_class.from_absolute('https://example.com/a?id=7&b=2#top'))
      expect(described_class.from_absolute('https://example.com/a?utm_source=x&ref=1').without_tracking_params.to_s)
        .to eq('https://example.com/a')
    end

    it 'removes AT Internet params and a tracking fragment', :aggregate_failures do
      urls = %w[https://example.com/a?at_medium=RSS&at_campaign=rss&id=1 https://example.com/a#ref=rss
                https://example.com/a?utm_source=x#ref=rss].map { described_class.from_absolute(_1) }

      expect(urls.map { _1.without_tracking_params.to_s })
        .to eq(%w[https://example.com/a?id=1 https://example.com/a https://example.com/a])
    end

    it 'collapses a tracker-only query to the bare URL', :aggregate_failures do
      keys = %w[dclid gbraid wbraid twclid yclid ysclid igshid mkt_tok _hsenc _hsmi __hstc __hssc __hsfp xtor
                itm_x mtm_x oly_enc_id PK_campaign hsa_x vero_x fb_action_ids UTM_Medium]
      bare = keys.map { described_class.from_absolute("https://example.com/a?#{_1}=1").without_tracking_params.to_s }

      expect(bare.uniq).to eq(['https://example.com/a'])
    end

    it 'keeps unanchored lookalikes and bare source, uid, cid', :aggregate_failures do
      %w[source uid cid xgclid gclid_x ga fb id_hsenc pk_id fb_comment_id ga_id gs_lcp stm_medium ga_source
         oly_x].each do |key|
        url = described_class.from_absolute("https://example.com/a?#{key}=1")

        expect(url.without_tracking_params).to equal(url)
      end
    end

    it 'removes a tracking name=value fragment of a newly listed key' do
      expect(described_class.from_absolute('https://example.com/a?id=1#utm_source=x').without_tracking_params.to_s)
        .to eq('https://example.com/a?id=1')
    end

    it 'unwraps Google and Facebook redirector links before stripping trackers', :aggregate_failures do
      target = 'https%3A%2F%2Fexample.org%2Fp%3Fid%3D1%26utm_source%3Dx'
      %W[https://www.google.com/url?q=#{target}&sa=t https://google.co.uk/url?sa=t&url=#{target}
         https://l.facebook.com/l.php?u=#{target}&h=AT0].each do |wrapped|
        expect(described_class.from_absolute(wrapped).without_tracking_params.to_s).to eq('https://example.org/p?id=1')
      end
    end

    it 'prefers q over url and keeps a double-encoded target wrapped', :aggregate_failures do
      both = 'https://www.google.com/url?url=https%3A%2F%2Fa.example%2F&q=https%3A%2F%2Fb.example%2F'
      double = described_class.from_absolute('https://www.google.com/url?q=https%253A%252F%252Fb.example%252Fp')

      expect(described_class.from_absolute(both).without_tracking_params.to_s).to eq('https://b.example/')
      expect(double.without_tracking_params).to equal(double)
    end

    it 'unwraps nested redirectors', :aggregate_failures do
      inner = 'https%3A%2F%2Fexample.org%2Fp'
      fb = "https%3A%2F%2Fl.facebook.com%2Fl.php%3Fu%3D#{inner}"
      url = described_class.from_absolute("https://www.google.com/url?q=#{fb}")

      expect(url.without_tracking_params.to_s).to eq('https://example.org/p')
    end

    it 'stops after the unwrap cap', :aggregate_failures do
      wrapped = 'https://example.org/p'
      7.times { wrapped = "https://www.google.com/url?q=#{Addressable::URI.encode_component(wrapped, '\\w')}" }
      once = described_class.from_absolute(wrapped).without_tracking_params

      expect(once.to_s.scan('google.com').size).to eq(2)
      expect(once.without_tracking_params.to_s).to eq('https://example.org/p')
    end

    it 'keeps a redirector link whose target is not an absolute http(s) URL', :aggregate_failures do
      urls = %w[https://www.google.com/url?q=cats https://www.google.com/url?q=/relative
                https://www.google.com/url?q=javascript:alert(1) https://www.google.com/url?sa=t
                https://www.google.com/url?q=ftp%3A%2F%2Fexample.org%2Fa https://l.facebook.com/l.php?u=%2Fa]

      parsed = urls.map { described_class.from_absolute(_1) }

      expect(parsed.map(&:without_tracking_params)).to eq(parsed)
    end

    it 'leaves look-alike hosts and other paths alone', :aggregate_failures do
      t = 'https%3A%2F%2Fexample.org%2Fp'
      urls = %W[https://notgoogle.com/url?q=#{t} https://google.com/search?q=#{t} https://example.com/l.php?u=#{t}]

      parsed = urls.map { described_class.from_absolute(_1) }

      expect(parsed.map(&:without_tracking_params)).to eq(parsed)
    end

    it 'is idempotent', :aggregate_failures do
      %w[https://www.google.com/url?q=https%3A%2F%2Fexample.org%2Fp%3F_hsenc%3D1%26id%3D2%23utm_x%3D1
         https://example.com/a?id=1&gclid=2#xtor=1].each do |s|
        once = described_class.from_absolute(s).without_tracking_params

        expect(once.without_tracking_params).to eq(once)
      end
    end

    it 'folds one trailing host dot' do
      expect(described_class.from_absolute('https://Example.com./a?fbclid=1').without_tracking_params.to_s)
        .to eq('https://example.com/a')
    end

    it 'keeps fragments that are anchors or carry a non-tracking name', :aggregate_failures do
      %w[#section #page=2 #xat_medium=1 #=ref].each do |fragment|
        url = described_class.from_absolute("https://example.com/a#{fragment}")

        expect(url.without_tracking_params).to equal(url)
      end
    end

    it 'returns the same URL when nothing is tracked', :aggregate_failures do
      url = described_class.from_absolute('https://example.com/a?refx=1&id=2')

      expect(url.without_tracking_params).to equal(url)
      expect(described_class.from_absolute('https://example.com/a').without_tracking_params.to_s)
        .to eq('https://example.com/a')
    end

    it 'does not mutate the original URL' do
      url = described_class.from_absolute('https://example.com/a?utm_source=x')

      url.without_tracking_params

      expect(url.to_s).to eq('https://example.com/a?utm_source=x')
    end
  end

  describe '#with_scheme' do
    it 'returns a copy with the scheme replaced', :aggregate_failures do
      url = described_class.from_absolute('http://example.com/a?x=1')

      expect(url.with_scheme('https')).to eq(described_class.from_absolute('https://example.com/a?x=1'))
      expect(url.to_s).to eq('http://example.com/a?x=1')
    end
  end

  describe '#with_query_values' do
    it 'returns a new url with the provided query values' do
      url = described_class.from_absolute('https://example.com/index.php?rest_route=%2F')
      updated = url.with_query_values(rest_route: '/wp/v2/posts', per_page: '100')
      expected = described_class.from_absolute('https://example.com/index.php?per_page=100&rest_route=/wp/v2/posts')

      expect(updated).to eq(expected)
    end

    it 'does not mutate the original url' do
      url = described_class.from_absolute('https://example.com/index.php?rest_route=%2F')

      url.with_query_values(rest_route: '/wp/v2/posts')

      expect(url.to_s).to eq('https://example.com/index.php?rest_route=/')
    end

    it 'stringifies nil to an empty query value' do
      url = described_class.from_absolute('https://example.com/a')

      expect(url.with_query_values(tag: nil).query_values).to eq('tag' => '')
    end

    it 'stringifies an array as one query value' do
      url = described_class.from_absolute('https://example.com/a')
      values = %w[a b]

      expect(url.with_query_values(tag: values).query_values).to eq('tag' => values.to_s)
    end

    it 'stringifies an object that only implements to_s' do
      url = described_class.from_absolute('https://example.com/a')
      value = Object.new

      expect(url.with_query_values(tag: value).query_values).to eq('tag' => value.to_s)
    end

    it 'stringifies a key that only implements to_s' do
      url = described_class.from_absolute('https://example.com/a')
      key = Object.new

      expect(url.with_query_values(key => '1').query_values).to eq(key.to_s => '1')
    end
  end

  describe 'delegation' do
    let(:url) { described_class.from_relative('/path', 'https://example.com') }

    it 'delegates scheme method' do
      expect(url.scheme).to eq('https')
    end

    it 'delegates host method' do
      expect(url.host).to eq('example.com')
    end

    it 'returns the registrable domain (eTLD+1)' do
      expect(described_class.from_absolute('https://www.news.example.com/').domain).to eq('example.com')
    end

    it 'uses the host for IP addresses instead of a public-suffix suffix' do
      expect(described_class.from_absolute('https://1.2.3.4/story').domain).to eq('1.2.3.4')
    end

    it 'has no domain without a host' do
      expect(described_class.new(Addressable::URI.parse('/a/b')).domain).to be_nil
    end

    it 'uses the bracketed host for an IPv6 literal, with or without a dotted IPv4 tail', :aggregate_failures do
      %w[[2001:db8::1] [::ffff:1.2.3.4] [::1.2.3.4]].each do |host|
        expect(described_class.from_absolute("https://#{host}/story").domain).to eq(host)
      end
    end

    it 'delegates path method' do
      expect(url.path).to eq('/path')
    end

    it 'delegates absolute? method' do
      expect(url.absolute?).to be true
    end

    it 'exposes an explicit port' do
      expect(described_class.from_absolute('http://example.com:8080/path').port).to eq(8080)
    end

    it 'exposes the query string' do
      expect(described_class.from_absolute('https://example.com/path?q=1').query).to eq('q=1')
    end

    it 'exposes the fragment' do
      expect(described_class.from_absolute('https://example.com/path#top').fragment).to eq('top')
    end

    it 'exposes the userinfo user' do
      expect(described_class.from_absolute('https://user@example.com/a').user).to eq('user')
    end

    it 'falls back to the host when there is no registrable domain' do
      expect(described_class.from_absolute('http://localhost/x').domain).to eq('localhost')
    end

    it 'treats private public-suffix entries as ordinary hosts' do
      expect(described_class.from_absolute('https://user.github.io/x').domain).to eq('github.io')
    end

    it 'resolves against its UTF-8 read list, not the locale-dependent PublicSuffix default' do
      allow(PublicSuffix::List).to receive(:default)
      described_class.from_absolute('https://www.example.com/').domain

      expect(PublicSuffix::List).not_to have_received(:default)
    end

    it 'resolves the domain without a UTF-8 locale', :slow do
      script = "require 'html2rss'; print Html2rss::Url.from_absolute('https://www.news.example.co.uk/x').domain"
      stdout, _stderr, _status = Open3.capture3(RbConfig.ruby, '-EUS-ASCII', '-Ilib', '-e', script)

      expect(stdout).to eq('example.co.uk')
    end
  end

  describe 'comparison' do
    let(:first_url) { described_class.from_relative('/path1', 'https://example.com') }
    let(:second_url) { described_class.from_relative('/path2', 'https://example.com') }
    let(:first_url_dup) { described_class.from_relative('/path1', 'https://example.com') }

    it 'compares equal URLs correctly' do
      expect(first_url).to eq(first_url_dup)
    end

    it 'compares different URLs correctly' do
      expect(first_url).not_to eq(second_url)
    end

    it 'compares URLs with spaceship operator for equality' do
      expect(first_url <=> first_url_dup).to eq(0)
    end

    it 'compares URLs with spaceship operator for inequality' do
      expect(first_url <=> second_url).not_to eq(0)
    end

    it 'orders URLs lexicographically by their string' do
      expect(first_url <=> second_url).to eq(-1)
    end

    it 'orders by the string form of a non-URL' do
      expect(first_url <=> 1).to eq(1)
    end

    it 'is not equal to the URL string' do
      expect(first_url).not_to eq(first_url.to_s)
    end

    it 'treats a subclass instance with the same URL as equal' do
      child = Class.new(described_class).from_absolute(first_url.to_s)

      expect(first_url).to eq(child)
    end

    it 'matches eql? when the normalized strings match' do
      expect(first_url).to eql(first_url_dup)
    end

    it 'rejects eql? for a different URL' do
      expect(first_url).not_to eql(second_url)
    end

    it 'hashes by the normalized URL string' do
      expect(first_url.hash).to eq(first_url.to_s.hash)
    end

    it 'includes the class, object id, and URI in inspect' do
      addressable = /#<Addressable::URI:0x[0-9a-f]+ URI:#{Regexp.escape(first_url.to_s)}>/
      expect(first_url.inspect).to match(/\A#<Html2rss::Url:#{first_url.object_id} @uri=#{addressable}>\z/)
    end
  end

  describe '.from_absolute_web' do
    it 'accepts http and https URLs', :aggregate_failures do
      expect(described_class.from_absolute_web('http://example.com/i.png').to_s).to eq('http://example.com/i.png')
      expect(described_class.from_absolute_web('https://example.com/i.png').to_s).to eq('https://example.com/i.png')
    end

    it 'rejects other schemes' do
      expect { described_class.from_absolute_web('ftp://example.com/i.png') }
        .to raise_error(Html2rss::InvalidUrl, "URL scheme 'ftp' is not supported")
    end

    it 'rejects relative URLs' do
      expect { described_class.from_absolute_web('/i.png') }
        .to raise_error(Html2rss::InvalidUrl, 'URL must be absolute')
    end

    it 'rejects http(s) URLs without a host', :aggregate_failures do
      %w[https:/x.com/i.png https:x.com/i.png http:///i.png].each do |url|
        expect { described_class.from_absolute_web(url) }.to raise_error(Html2rss::InvalidUrl, 'URL must have a host')
      end
      expect { described_class.for_channel('http:///') }.to raise_error(Html2rss::InvalidUrl, 'URL must have a host')
    end
  end

  describe '.resolve_web' do
    it 'drops a non-http(s) reference by default' do
      expect(described_class.resolve_web('mailto:a@example.com')).to be_nil
    end

    it 'keeps a non-http(s) reference when web_only is false' do
      resolved = described_class.resolve_web('mailto:a@example.com', nil, web_only: false)

      expect(resolved.to_s).to eq('mailto:a@example.com')
    end

    it 'resolves a reference, padded or relative, to its absolute http(s) URL', :aggregate_failures do
      expect(described_class.resolve_web(' /a.mp3 ', 'https://example.com/feed/').to_s).to eq('https://example.com/a.mp3')
      expect(described_class.resolve_web('//cdn.example.net/a.mp3', 'https://example.com/').to_s)
        .to eq('https://cdn.example.net/a.mp3')
      expect(described_class.resolve_web('http://example.net/a.mp3').to_s).to eq('http://example.net/a.mp3')
    end

    it 'is nil for a blank, unparseable, base-less relative or non-http(s) reference', :aggregate_failures do
      [nil, '', ' ', 'a.mp3', 'javascript:alert(1)//a.mp3', 'data:audio/mpeg;base64,AAAA', 'ftp://example.com/a.mp3',
       'mailto:a@example.com'].each { expect(described_class.resolve_web(_1)).to be_nil }
      expect([nil, '', ' '].map { described_class.resolve_web(_1, 'https://example.com/') }).to eq([nil, nil, nil])
      expect(described_class.resolve_web('javascript:alert(1)', 'https://example.com/')).to be_nil
      expect(described_class.resolve_web('http://exa mple.com/', 'https://example.com/')).to be_nil
    end

    it 'is nil for an http(s) reference without a host, with or without a base', :aggregate_failures do
      refs = %w[https:/x.com/a.jpg https:x.com/a.jpg http:///a.jpg]

      expect(refs.map { described_class.resolve_web(_1) }).to eq([nil, nil, nil])
      expect(refs.map { described_class.resolve_web(_1, 'https://example.com/p/') }).to eq([nil, nil, nil])
    end

    it 'is nil for an http(s) reference without a host when web_only is false' do
      refs = %w[https:/x.com/a.jpg https:x.com/a.jpg http:///a.jpg]

      expect(refs.map { described_class.resolve_web(_1, 'https://example.com/p/', web_only: false) })
        .to eq([nil, nil, nil])
    end

    it 'keeps a host-less non-http(s) reference and resolves a relative one when web_only is false',
       :aggregate_failures do
      expect(described_class.resolve_web('mailto:a@example.com', 'https://example.com/', web_only: false).to_s)
        .to eq('mailto:a@example.com')
      expect(described_class.resolve_web('x.com/a.jpg', 'https://example.com/p/', web_only: false).to_s)
        .to eq('https://example.com/p/x.com/a.jpg')
    end

    it 'resolves a relative reference that looks like a host against a valid base' do
      expect(described_class.resolve_web('x.com/a.jpg', 'https://example.com/p/').to_s)
        .to eq('https://example.com/p/x.com/a.jpg')
    end
  end

  describe '#web?' do
    it 'is true only for http and https' do
      web = %w[http://example.com/ https://example.com/ ftp://example.com/ mailto:a@example.com]
            .map { described_class.from_absolute(_1).web? }

      expect(web).to eq([true, true, false, false])
    end

    it 'is false for an http(s) URL without a host or with an empty one' do
      web = %w[https:/x.com/a.jpg https:x.com/a.jpg http:///a.jpg].map { described_class.from_absolute(_1).web? }

      expect(web).to eq([false, false, false])
    end
  end

  describe '.for_channel' do
    context 'with valid absolute URLs' do
      {
        'https://example.com' => 'https://example.com/',
        'http://example.com' => 'http://example.com/',
        'https://www.example.com/path' => 'https://www.example.com/path',
        'http://subdomain.example.com:8080/path?query=value#fragment' => 'http://subdomain.example.com:8080/path?query=value#fragment',
        'https://example.com/path with spaces' => 'https://example.com/path%20with%20spaces',
        'https://example.com/path@segment' => 'https://example.com/path@segment',
        'https://social.example/@someone' => 'https://social.example/@someone'
      }.each_pair do |input_url, expected_url|
        it "accepts #{input_url.inspect} and returns normalized URL" do
          result = described_class.for_channel(input_url)
          expect(result).to be_a(described_class)
        end

        it "normalizes #{input_url.inspect} to #{expected_url.inspect}" do
          result = described_class.for_channel(input_url)
          expect(result.to_s).to eq(expected_url)
        end
      end
    end

    context 'with invalid relative URLs' do
      [
        '/relative/path',
        'relative/path',
        './relative/path',
        '../relative/path'
      ].each do |relative_url|
        it "raises InvalidUrl for relative URL #{relative_url.inspect}" do
          expect { described_class.for_channel(relative_url) }
            .to raise_error(Html2rss::InvalidUrl, 'URL must be absolute')
        end
      end
    end

    context 'with URLs containing @ character outside the path' do
      [
        'https://user@example.com',
        'https://:secret@example.com',
        'https://example.com?param=value@test',
        'https://example.com/#frag@test'
      ].each do |url_with_at|
        it "raises InvalidUrl for URL with @ character: #{url_with_at.inspect}" do
          expect { described_class.for_channel(url_with_at) }
            .to raise_error(Html2rss::InvalidUrl, 'URL must not contain an @ character')
        end
      end
    end

    context 'with unsupported schemes' do
      [
        'ftp://example.com',
        'file:///path/to/file',
        'javascript:alert("test")',
        'data:text/plain,test'
      ].each do |unsupported_url|
        it "raises InvalidUrl for unsupported scheme: #{unsupported_url.inspect}" do
          expect { described_class.for_channel(unsupported_url) }
            .to raise_error(Html2rss::InvalidUrl, /URL scheme '[^']+' is not supported/)
        end
      end

      it 'raises InvalidUrl for mailto URL (unsupported scheme)' do
        expect { described_class.for_channel('mailto:test@example.com') }
          .to raise_error(Html2rss::InvalidUrl, "URL scheme 'mailto' is not supported")
      end
    end

    context 'with edge cases' do
      it 'returns nil for nil input' do
        expect(described_class.for_channel(nil)).to be_nil
      end

      it 'returns nil for empty string' do
        expect(described_class.for_channel('')).to be_nil
      end

      it 'returns nil for whitespace-only string' do
        expect(described_class.for_channel('   ')).to be_nil
      end

      it 'strips surrounding whitespace' do
        expect(described_class.for_channel('  https://example.com/a  ').to_s).to eq('https://example.com/a')
      end
    end

    context 'with malformed URLs' do
      it 'raises InvalidUrl for malformed URL' do
        expect { described_class.for_channel('not-a-url') }
          .to raise_error(Html2rss::InvalidUrl, 'URL must be absolute')
      end

      it 'raises InvalidUrl for URL with only scheme' do
        expect { described_class.for_channel('https://') }
          .to raise_error(Html2rss::InvalidUrl, 'URL must be absolute')
      end
    end
  end

  describe '.extract_from_html' do
    it 'extracts canonical link' do
      html = '<html><head><link rel="canonical" href="https://example.com/canonical"></head></html>'
      expect(described_class.extract_from_html(html).to_s).to eq('https://example.com/canonical')
    end

    it 'extracts og:url' do
      html = '<html><head><meta property="og:url" content="https://example.com/og-url"></head></html>'
      expect(described_class.extract_from_html(html).to_s).to eq('https://example.com/og-url')
    end

    it 'extracts twitter:url' do
      html = '<html><head><meta name="twitter:url" content="https://example.com/twitter-url"></head></html>'
      expect(described_class.extract_from_html(html).to_s).to eq('https://example.com/twitter-url')
    end

    it 'extracts base href' do
      html = '<html><head><base href="https://example.com/base-href"></head></html>'
      expect(described_class.extract_from_html(html).to_s).to eq('https://example.com/base-href')
    end

    it 'returns nil if no indicator matches' do
      html = '<html><head></head><body>hello</body></html>'
      expect(described_class.extract_from_html(html)).to be_nil
    end

    it 'returns nil on invalid URL extracted' do
      html = '<html><head><link rel="canonical" href="not-a-url"></head></html>'
      expect(described_class.extract_from_html(html)).to be_nil
    end

    it 'prefers a canonical link over og:url' do
      html = '<link rel="canonical" href="https://example.com/canonical">' \
             '<meta property="og:url" content="https://example.com/og-url">'
      expect(described_class.extract_from_html(html).to_s).to eq('https://example.com/canonical')
    end

    it 'skips an invalid canonical link and uses og:url' do
      html = '<link rel="canonical" href="not-a-url">' \
             '<meta property="og:url" content="https://example.com/og-url">'
      expect(described_class.extract_from_html(html).to_s).to eq('https://example.com/og-url')
    end

    it 'strips whitespace around an extracted URL' do
      html = '<html><head><link rel="canonical" href="  https://example.com/canonical  "></head></html>'

      expect(described_class.extract_from_html(html).to_s).to eq('https://example.com/canonical')
    end
  end

  describe 'immutability' do
    let(:url) { described_class.from_relative('/path', 'https://example.com') }

    it 'is frozen' do
      expect(url).to be_frozen
    end

    it 'leaves the wrapped URI unfrozen so Addressable keeps its normalized memo', :aggregate_failures do
      uri = Addressable::URI.parse('https://example.com/a').normalize

      described_class.new(uri)

      expect(uri).not_to be_frozen
    end

    it 'does not mutate its wrapped URI through with_path or with_query_values', :aggregate_failures do
      base = described_class.from_absolute('https://example.com/a')

      base.with_path('/b')
      base.with_query_values('q' => '1')

      expect(base.to_s).to eq('https://example.com/a')
    end

    it 'freezes path segments' do
      expect(url.path_segments).to be_frozen
    end
  end
end
