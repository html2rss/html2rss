# frozen_string_literal: true

RSpec.describe Html2rss::Url do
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

    describe 'with a Url base' do
      bases = %w[
        https://bücher.example/a/b/ https://EXAMPLE.com/a/b/ https://example.com:443/a/b/
        https://user:pw@example.com/a/b/ https://example.com./a/b/ https://example.com/a/b/?x=1#frag
        https://example.com/a%20b/c%2Fd/ http://[2001:db8::1]/a/b/
      ]
      refs = ['c', '../c', '/c?q=1', '//other/c#f', 'c\\d', '']

      bases.product(refs).each do |base_text, ref|
        it "resolves #{ref.inspect} against #{base_text} as against its text, leaving the base unchanged" do
          base = described_class.from_absolute(base_text)
          text = base.to_s
          outcome = ->(from) { attempt.call { described_class.from_relative(ref, from) } }
          expected = outcome.call(text)

          expect([outcome.call(base).to_s, base.to_s]).to eq([expected.to_s, text])
        end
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
      absolute = described_class.from_absolute('http://example.com/b')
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
      ['a\\b?q=x\\y#f\\g', 'HTTPS://example.com/'] => 'https://example.com/a/b?q=x\\y#f\\g'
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
      'https://example.com/a\\b?q=x\\y#f\\g' => 'https://example.com/a/b?q=x\\y#f\\g',
      'https://example.com/a?x=1\\2' => 'https://example.com/a?x=1\\2',
      'https://example.com/a#x\\y' => 'https://example.com/a#x\\y'
    }.each_pair do |raw, expected|
      it "reads #{raw.inspect} as #{expected}", :aggregate_failures do
        expect(described_class.from_absolute(raw).to_s).to eq(expected)
        expect(described_class.from_relative(raw, 'https://example.net/').to_s).to eq(expected)
      end
    end

    it 'rejects a relative reference against a base without a scheme' do
      expect { described_class.from_relative('files\\a.pdf', 'example.net/base/') }.to raise_error(Html2rss::InvalidUrl)
    end

    it 'keeps the authority host when a backslash precedes an @ (no host smuggling)', :aggregate_failures do
      url = described_class.from_absolute('https://example.com\\@evil.example/')

      expect(url.host).to eq('example.com')
      expect(url.to_s).to eq('https://example.com/@evil.example/')
      expect(described_class.resolve_web('\\\\example.com\\@evil.example/', 'https://example.net/').host)
        .to eq('example.com')
    end

    it 'reads them as separators in every special scheme and leaves opaque URLs untouched', :aggregate_failures do
      expect(described_class.from_absolute('ftp://example.com/a\\b').to_s).to eq('ftp://example.com/a/b')
      expect(described_class.from_relative('a\\b', 'ftp://example.com/x/').to_s).to eq('ftp://example.com/x/a/b')
      expect(described_class.sanitize('mailto:a\\b@example.com').to_s).to eq('mailto:a\\b@example.com')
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

    it 'reads an http(s) URL with extra slashes as a browser does, and keeps host-less mailto', :aggregate_failures do
      expect(described_class.sanitize('see http:///a.jpg now').to_s).to eq('http://a.jpg/')
      expect(described_class.sanitize('https:\\\\/a.jpg').to_s).to eq('https://a.jpg/')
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
      'https:\\\\example.com\\a?q=x\\y' => 'https://example.com/a?q=x\\y',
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

  describe 'host handling (WHATWG host parser)' do
    {
      'a Unicode IDN' => ['http://bücher.example/a', 'xn--bcher-kva.example'],
      'a punycode IDN' => ['http://xn--bcher-kva.example/a', 'xn--bcher-kva.example'],
      'localhost' => ['http://localhost/a', 'localhost'],
      'an IPv4 literal' => ['http://1.2.3.4/a', '1.2.3.4'],
      'a bracketed IPv6 literal' => ['http://[::1]/a', '[::1]'],
      'a trailing dot' => ['http://example.com./a', 'example.com.'],
      'an uppercase host' => ['http://EXAMPLE.com/a', 'example.com'],
      'an underscore label' => ['http://a_b.example.com/a', 'a_b.example.com'],
      'a leading hyphen' => ['http://-a.example/a', '-a.example'],
      'an IPv4 octet with a leading zero (canonicalized)' => ['http://01.2.3.4/a', '1.2.3.4'],
      'an octal IPv4 literal (canonicalized)' => ['http://0177.0.0.1/a', '127.0.0.1'],
      'a hexadecimal IPv4 literal (canonicalized)' => ['http://0x7f.1/a', '127.0.0.1'],
      'a 64 character label' => ["http://#{'a' * 64}.example/a", "#{'a' * 64}.example"]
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
      'a bracketed IPv4 literal' => 'http://[1.2.3.4]/a',
      'an encoded space' => 'http://a%20b.example/a',
      'an encoded control character' => 'http://exa%00mple.com/a',
      'an out-of-range IPv4 literal' => 'http://999.1.1.1/a',
      'a numeric last label' => 'http://example.123/a',
      'a space' => 'http://a b.example/a',
      'a control character' => "http://a\u0001b.example/a"
    }.each do |name, raw|
      it "rejects #{name}" do
        expect { described_class.from_absolute(raw) }.to raise_error(Html2rss::InvalidUrl)
      end
    end

    it 'rejects a malformed host resolved from a relative reference' do
      expect { described_class.from_relative('http://[bad/x', 'https://example.com/') }
        .to raise_error(Html2rss::InvalidUrl)
    end

    it 'keeps a hostless URL valid' do
      expect(described_class.from_relative('/a/b', 'https://example.com/').to_s).to eq('https://example.com/a/b')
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
      'http://www.example.com/foo%20bar' => 'www.example.com: Foo bar',
      'http://www.example.com/foo+bar' => 'www.example.com: Foo+bar',
      'http://www.example.com/caf%C3%A9/x' => 'www.example.com: Café X',
      'http://www.example.com/%FF/x' => "www.example.com: \uFFFD X"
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

    it 'decodes plus signs and escapes in names and values, scrubbing invalid UTF-8' do
      url = described_class.from_absolute('https://example.com/?a+b%2B%FF=c+d%2B%FF')

      expect(url.query_values).to eq("a b+\uFFFD" => "c d+\uFFFD")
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

  describe 'percent-escape case' do
    let(:lower) { described_class.from_absolute('https://example.com/caf%c3%a9/a%2fb?q=%d9%81&r=1') }
    let(:upper) { described_class.from_absolute('https://example.com/caf%C3%A9/a%2Fb?q=%D9%81&r=1') }

    it 'keeps the case written in #to_s', :aggregate_failures do
      expect(lower.to_s).to include('%c3%a9')
      expect(upper.to_s).to include('%C3%A9')
    end

    it 'treats URLs differing only in escape case as equal, hashing and ordering alike', :aggregate_failures do
      expect(lower).to eq(upper)
      expect(lower).to eql(upper)
      expect(lower.hash).to eq(upper.hash)
      expect([lower, upper].uniq.size).to eq(1)
    end

    it 'orders them as equal both ways', :aggregate_failures do
      expect(lower <=> upper).to eq(0)
      expect(upper <=> lower).to eq(0)
    end

    it 'does not decode escapes', :aggregate_failures do
      expect(described_class.from_absolute('https://example.com/a%2Fb'))
        .not_to eq(described_class.from_absolute('https://example.com/a/b'))
    end

    it 'matches same_document?, article_identity and same_article?', :aggregate_failures do
      expect(lower).to be_same_document(upper)
      expect(lower.article_identity).to eq(upper.article_identity)
      expect(lower).to be_same_article(upper)
    end

    it 'owns the upcasing used for GUIDs', :aggregate_failures do
      expect(described_class.upcase_escapes('/a%2fb%d9%81 100%')).to eq('/a%2Fb%D9%81 100%')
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
    it 'upcases percent-escape hex in the path without decoding' do
      url = described_class.from_absolute('https://example.com/a%2fb/')

      expect(url.article_location).to eq(['example.com', nil, '/a%2Fb'])
    end

    it 'is host, port, and slash-stripped path, whatever the query', :aggregate_failures do
      expect(described_class.from_absolute('https://example.com/a/?id=1#top').article_location)
        .to eq(['example.com', nil, '/a'])
      expect(described_class.from_absolute('https://example.com:8443/a').article_location)
        .to eq(['example.com', 8443, '/a'])
    end
  end

  describe '#article_params' do
    it 'keeps pairs raw and matches ignored names whatever their escape case', :aggregate_failures do
      url = described_class.from_absolute('https://example.com/a?tag%5b%5d=x&id=1')

      expect(url.article_params).to eq(%w[id=1 tag%5b%5d=x])
      expect(url.article_params(ignoring: Set['tag%5B%5D'])).to eq(%w[id=1])
    end

    it 'matches a lowercase ignored name against an uppercase param', :aggregate_failures do
      url = described_class.from_absolute('https://example.com/a?tag%5B%5D=x&id=1')

      expect(url.article_params(ignoring: Set['tag%5b%5d'])).to eq(%w[id=1])
    end

    it 'sorts identity params by their folded form', :aggregate_failures do
      one = described_class.from_absolute('https://example.com/a?x%aa=1&x%AB=1')
      other = described_class.from_absolute('https://example.com/a?x%AA=1&x%AB=1')

      expect(one.article_identity).to eq(other.article_identity)
    end

    it 'folds ignored names in article_identity', :aggregate_failures do
      url = described_class.from_absolute('https://example.com/a?tag%5b%5d=x&id=1')
      plain = described_class.from_absolute('https://example.com/a?id=1')

      expect(url.article_identity(ignoring: Set['tag%5B%5D'])).to eq(plain.article_identity)
    end

    it 'is the sorted non-tracking pairs less the ignored names', :aggregate_failures do
      url = described_class.from_absolute('https://example.com/a?b=2&utm_term=t&pos=top&a=1')

      expect(url.article_params).to eq(%w[a=1 b=2 pos=top])
      expect(url.article_params(ignoring: Set['pos'])).to eq(%w[a=1 b=2])
    end

    it 'upcases percent-escape hex in the identity without decoding', :aggregate_failures do
      url = described_class.from_absolute('https://example.com/a?q=%d9%81&b=%2f')

      expect(url.article_identity.last).to eq(%w[b=%2F q=%D9%81])
    end

    it 'is one shared empty list without a query', :aggregate_failures do
      plain = described_class.from_absolute('https://example.com/a')

      expect(plain.article_params).to be_empty
      expect(plain.article_params).to equal(described_class.from_absolute('https://example.com/b').article_params)
    end
  end

  describe '#without_params' do
    it 'matches names whatever their escape case', :aggregate_failures do
      url = described_class.from_absolute('https://example.com/a?tag%5b%5d=x&id=1')

      expect(url.without_params(Set['tag%5B%5D']).to_s).to eq('https://example.com/a?id=1')
      expect(url.without_params(Set['tag%5b%5d']).to_s).to eq('https://example.com/a?id=1')
    end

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
      7.times { wrapped = "https://www.google.com/url?q=#{CGI.escapeURIComponent(wrapped)}" }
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

    it 'keeps a trailing host dot, as a browser does' do
      expect(described_class.from_absolute('https://Example.com./a?fbclid=1').without_tracking_params.to_s)
        .to eq('https://example.com./a')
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
      expected = described_class.from_absolute('https://example.com/index.php?per_page=100&rest_route=%2Fwp%2Fv2%2Fposts')

      expect(updated).to eq(expected)
    end

    it 'does not mutate the original url' do
      url = described_class.from_absolute('https://example.com/index.php?rest_route=%2F')

      url.with_query_values(rest_route: '/wp/v2/posts')

      expect(url.to_s).to eq('https://example.com/index.php?rest_route=%2F')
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

    it 'orders by the escape-folded form, whatever the escape case', :aggregate_failures do
      early = described_class.from_absolute('https://example.com/a%2fb')
      late = described_class.from_absolute('https://example.com/a%2Fc')

      expect(early <=> late).to eq(-1)
      expect(late <=> early).to eq(1)
      expect([late, early].sort).to eq([early, late])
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
      expect(first_url.inspect)
        .to eq("#<Html2rss::Url:#{first_url.object_id} @uri=#<URI::Generic #{first_url}>>")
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

    it 'reads an http(s) URL with missing slashes as a browser does', :aggregate_failures do
      urls = %w[https:/x.com/i.png https:x.com/i.png http:///i.png].map { described_class.from_absolute_web(_1).to_s }

      expect(urls).to eq(%w[https://x.com/i.png https://x.com/i.png http://i.png/])
    end

    it 'rejects an http(s) URL without any host' do
      expect { described_class.for_channel('http://') }.to raise_error(Html2rss::InvalidUrl, 'URL must be absolute')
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

    it 'reads an http(s) reference with missing slashes as a browser does, with or without a base',
       :aggregate_failures do
      refs = %w[https:/x.com/a.jpg https:x.com/a.jpg http:///a.jpg]

      expect(refs.map { described_class.resolve_web(_1)&.to_s }).to eq(%w[https://x.com/a.jpg https://x.com/a.jpg http://a.jpg/])
      expect(refs.map { described_class.resolve_web(_1, 'https://example.com/p/')&.to_s })
        .to eq(%w[https://example.com/x.com/a.jpg https://example.com/p/x.com/a.jpg http://a.jpg/])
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

  describe 'a fully qualified host (trailing dot)' do
    it 'is a distinct origin from the host without it, as in a browser', :aggregate_failures do
      plain, dotted = %w[http://example.com/a http://example.com./a].map { described_class.from_absolute(_1) }

      expect(dotted.host).to eq('example.com.')
      expect([plain == dotted, plain.same_document?(dotted)]).to eq([false, false])
      expect(plain.article_identity).not_to eq(dotted.article_identity)
    end
  end

  describe '#with_scheme to a scheme whose default port the URL carries' do
    it 'drops the port', :aggregate_failures do
      downgraded = described_class.from_absolute('https://h.example:80/p').with_scheme('http')

      expect(downgraded.to_s).to eq('http://h.example/p')
      expect(downgraded.port).to be_nil
    end
  end
end
