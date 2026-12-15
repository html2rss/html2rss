# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Config::Validator do
  subject(:result) { described_class.new.call(config) }

  let(:base) do
    {
      channel: { url: 'https://example.com' },
      selectors: { items: { selector: '.article' } }
    }
  end

  describe '.registry_id?' do
    it 'accepts ids whose segments are plain names' do
      expect(%w[a a/b a.b-c_d x.yml.bak a.tmp].map { described_class.registry_id?(_1) }).to all(be(true))
    end

    it 'rejects bad characters and unsafe segments' do
      bad = ['', 'A', 'a b', 'a//b', '/a', 'a/', '.', '..', 'a/../b', 'a.yml', 'a/b.yml', 'a.tmp-1', 'a/b.tmp-x']
      expect(bad.map { described_class.registry_id?(_1) }).to all(be(false))
    end
  end

  describe '.registry_alias?' do
    it 'accepts legacy feed names' do
      expect(['my_feed', 'heiseOnline', 'foo-bar.v2', 'a', '1', 'a' * 128].map { described_class.registry_alias?(_1) })
        .to all(be(true))
    end

    it 'rejects paths, dot-only, empty and overlong names' do
      bad = ['', '.', '..', '../x', 'a/b', '/a', '-a', '_a', '.a', 'a b', 'a' * 129]
      expect(bad.map { described_class.registry_alias?(_1) }).to all(be(false))
    end
  end

  describe 'registry identity' do
    def registry_result(registry) = described_class.new.call(base.merge(registry:))

    it 'accepts a valid registry id with aliases' do
      expect(registry_result({ id: 'example.com/news', aliases: ['example.com-old'] })).to be_success
    end

    it 'accepts legacy feed names as aliases but keeps mixed-case ids rejected', :aggregate_failures do
      expect(registry_result({ id: 'example.com/news', aliases: %w[my_feed heiseOnline foo-bar.v2] })).to be_success
      expect(registry_result({ id: 'heiseOnline' })).to be_failure
    end

    [
      { id: 'Example.com/News' },
      { id: 'example.com/news', aliases: ['bad id'] },
      { aliases: [] },
      { id: 'a//b' }, { id: '/a' }, { id: 'a/' }, { id: '.' }, { id: 'a/..' }, { id: 'a/./b' },
      { id: 'a.yml' }, { id: 'a.yml/b' }, { id: 'a.tmp-1' }, { id: 'a/b.tmp-x/c' },
      { id: 'a', aliases: ['b//c'] }, { id: 'a', aliases: ['..'] },
      { id: 'a', aliases: ['../x'] }, { id: 'a', aliases: ['a/b'] }, { id: 'a', aliases: ['.'] },
      { id: 'a', aliases: [''] }, { id: 'a', aliases: ['b' * 129] }, { id: 'a', aliases: ['a'] },
      { id: 'a', aliases: %w[b b] }
    ].each do |registry|
      it "rejects #{registry.inspect}" do
        expect(registry_result(registry)).to be_failure
      end
    end
  end

  describe 'selectors path bubbling' do
    let(:config) do
      base.merge(
        selectors: {
          items: { selector: '.article', pagination: { strategy: 'invalid_strategy' } }
        }
      )
    end

    it 'prefixes nested selector paths under :selectors', :aggregate_failures do
      expect(result).to be_failure
      expect(result.errors.map(&:path)).to include(%i[selectors items pagination])
    end
  end

  describe 'selector extractor path bubbling' do
    let(:config) do
      base.merge(
        selectors: {
          items: { selector: '.article' },
          title: { selector: 'h1', extractor: 'nope' }
        }
      )
    end

    it 'keeps the dynamic selector key and leaf', :aggregate_failures do
      expect(result).to be_failure
      expect(result.errors.map(&:path)).to include(%i[selectors title extractor])
    end
  end

  describe 'channel language' do
    let(:config) { base.merge(channel: { url: 'https://example.com', language: }) }

    %w[en en-US de zh-Hant zh-Hans zh-Hans-CN sr-Latn sr-Latn-RS].each do |tag|
      context "with #{tag}" do
        let(:language) { tag }

        it('is accepted') { expect(result).to be_success }
      end
    end

    %w[zh-hant zh-HANT ZH-Hant zh-Hant-cn zh-CN-Hans zh-Hant-Latn zh_Hant zh-Han zh-Hants zh- Hant zho zh-Hant-
       zh-Hans-CN-x].each do |tag|
      context "with #{tag.inspect}" do
        let(:language) { tag }

        it 'is rejected', :aggregate_failures do
          expect(result).to be_failure
          expect(result.errors.map(&:path)).to eq([%i[channel language]])
        end
      end
    end

    context 'with a trailing newline' do
      let(:language) { "zh-Hant\n" }

      it('is rejected') { expect(result).to be_failure }
    end
  end

  describe 'channel time_zone' do
    let(:config) { base.merge(channel: { url: 'https://example.com', time_zone: }) }

    ['Europe/Berlin', 'UTC', '', nil].each do |zone|
      context "with #{zone.inspect}" do
        let(:time_zone) { zone }

        it('is accepted') { expect(result).to be_success }
      end
    end

    context 'with an unknown identifier' do
      let(:time_zone) { 'Mars/Olympus' }

      it 'is rejected on the time_zone key', :aggregate_failures do
        expect(result).to be_failure
        expect(result.errors.to_h).to eq(channel: { time_zone: ['is not a known IANA time zone identifier'] })
      end
    end
  end

  describe 'user-YAML edge rules' do
    {
      'relative channel url' => [{ channel: { url: '/relative' } }, [[%i[channel url], 'URL must be absolute']]],
      'channel url with unsupported scheme' => [
        { channel: { url: 'ftp://example.com' } },
        [[%i[channel url], "URL scheme 'ftp' is not supported"]]
      ],
      'host-less channel url' => [
        { channel: { url: 'http:///feed' } },
        [[%i[channel url], 'URL must have a host']]
      ],
      'host-less channel image' => [
        { channel: { url: 'https://example.com', image: 'https:/x.com/i.png' } },
        [[%i[channel image], 'URL must have a host']]
      ],
      'channel url with @ in query' => [
        { channel: { url: 'https://example.com/?q=@x' } },
        [[%i[channel url], 'URL must not contain an @ character']]
      ],
      'channel url with @ in fragment' => [
        { channel: { url: 'https://example.com/#@x' } },
        [[%i[channel url], 'URL must not contain an @ character']]
      ],
      'channel url with @ in path' => [{ channel: { url: 'https://example.com/@x' } }, []],
      'blank channel url' => [{ channel: { url: '' } }, [[%i[channel url], 'must be filled']]],
      'relative channel image' => [
        { channel: { url: 'https://example.com', image: '/img.png' } },
        [[%i[channel image], 'URL must be absolute']]
      ],
      'malformed channel image' => [
        { channel: { url: 'https://example.com', image: 'not a uri' } },
        [[%i[channel image], 'URL must be absolute']]
      ],
      'non-http channel image' => [
        { channel: { url: 'https://example.com', image: 'ftp://example.com/i.png' } },
        [[%i[channel image], "URL scheme 'ftp' is not supported"]]
      ],
      'absolute channel image' => [{ channel: { url: 'https://example.com', image: 'https://example.com/i.png' } }, []],
      'non-positive channel ttl' => [
        { channel: { url: 'https://example.com', ttl: 0 } },
        [[%i[channel ttl], 'must be greater than 0']]
      ],
      'non-positive auto_source limit' => [
        { auto_source: { limit: 0 } },
        [[%i[auto_source limit], 'must be greater than 0']]
      ],
      'non-positive request max_requests' => [
        { request: { max_requests: 0 } },
        [[%i[request max_requests], 'must be greater than 0']]
      ],
      'non-positive request total_timeout_seconds' => [
        { request: { total_timeout_seconds: 0 } },
        [[%i[request total_timeout_seconds], 'must be greater than 0']]
      ],
      'negative request max_redirects' => [
        { request: { max_redirects: -1 } },
        [[%i[request max_redirects], 'must be greater than or equal to 0']]
      ],
      'filters exclude by title and url' => [
        { filters: { exclude: [{ field: 'title', contains: 'a' }, { field: 'url', contains: 'b' }] } }, []
      ],
      'filters exclude with an unknown field' => [
        { filters: { exclude: [{ field: 'body', contains: 'a' }] } },
        [[[:filters, :exclude, 0, :field], 'must be one of: title, url']]
      ],
      'filters exclude with an empty contains' => [
        { filters: { exclude: [{ field: 'title', contains: '' }] } },
        [[[:filters, :exclude, 0, :contains], 'must be filled']]
      ],
      'invalid items.exclude CSS' => [
        { selectors: { items: { selector: 'article', exclude: 'a[' } } },
        [[%i[selectors items exclude], 'must be a valid CSS selector']]
      ],
      'valid items.exclude CSS' => [{ selectors: { items: { selector: 'article', exclude: '.ad, a[href]' } } }, []],
      'enrich with defaults' => [{ enrich: { article_metadata: true } }, []],
      'enrich max_fetches at the hard maximum' => [{ enrich: { article_metadata: true, max_fetches: 10 } }, []],
      'enrich max_fetches above the hard maximum' => [
        { enrich: { article_metadata: true, max_fetches: 11 } },
        [[%i[enrich max_fetches], 'must be less than or equal to 10']]
      ],
      'non-positive enrich max_fetches' => [
        { enrich: { max_fetches: 0 } },
        [[%i[enrich max_fetches], 'must be greater than 0']]
      ],
      'zero request max_redirects' => [{ request: { max_redirects: 0 } }, []],
      'positive request max_requests' => [{ request: { max_requests: 1 } }, []],
      'botasaurus max_retries above limit' => [
        { request: { botasaurus: { max_retries: 99 } } },
        [[%i[request botasaurus max_retries], 'must be less than or equal to 3']]
      ],
      'botasaurus socks proxy' => [
        { request: { botasaurus: { proxy: 'socks5://proxy.test:1080' } } },
        [[%i[request botasaurus proxy], 'is in invalid format']]
      ],
      'botasaurus http proxy with credentials' => [
        { request: { botasaurus: { proxy: 'http://user:pass@proxy.test:8080' } } }, []
      ],
      'botasaurus caller string' => [
        { request: { botasaurus: { caller: 'create' } } }, []
      ],
      'botasaurus caller non-string' => [
        { request: { botasaurus: { caller: 1 } } },
        [[%i[request botasaurus caller], 'must be a string']]
      ],
      'botasaurus unknown option' => [
        { request: { botasaurus: { bogus: 1 } } },
        [[%i[request botasaurus bogus], 'is not allowed']]
      ],
      'unknown scraper' => [
        { auto_source: { scraper: { bogus: { enabled: true } } } },
        [[%i[auto_source scraper bogus enabled], 'is not allowed']]
      ],
      'non-boolean cleanup keep_sponsored' => [
        { auto_source: { cleanup: { keep_sponsored: 'yes' } } },
        [[%i[auto_source cleanup keep_sponsored], 'must be boolean']]
      ],
      'non-boolean cleanup keep_different_domain' => [
        { auto_source: { cleanup: { keep_different_domain: 'yes' } } },
        [[%i[auto_source cleanup keep_different_domain], 'must be boolean']]
      ],
      'non-boolean entry_resolution enabled' => [
        { auto_source: { entry_resolution: { enabled: 'yes' } } },
        [[%i[auto_source entry_resolution enabled], 'must be boolean']]
      ],
      'boolean cleanup flags' => [
        { auto_source: { cleanup: { keep_sponsored: true, keep_different_domain: false } } }, []
      ],
      'string scraper option value' => [
        { auto_source: { scraper: { html: { minimum_selector_frequency: '2' } } } },
        [[%i[auto_source scraper html minimum_selector_frequency], 'must be an integer']]
      ],
      'known scraper options' => [
        { auto_source: { scraper: { sitemap: { enabled: true, min_priority: 1, max_age_days: 7 },
                                    html: { minimum_selector_frequency: 2 } } } },
        []
      ],
      'non-string header value' => [{ headers: { 'X' => 1 } },
                                    [[[:headers, 'X'], 'must be a String, but got Integer']]],
      'parameter definitions' => [{ parameters: { q: { type: 'string', default: 'ruby' }, n: {} } }, []],
      'non-mapping parameter definition' => [{ parameters: { q: 'ruby' } },
                                             [[%i[parameters q], 'must be a mapping with optional type and default']]],
      'non-string parameter type' => [{ parameters: { q: { type: 1 } } },
                                      [[%i[parameters q type], 'must be a string']]],
      'invalid stylesheet type' => [
        { stylesheets: [{ href: 'a', type: 'text/x' }] },
        [[[:stylesheets, 0, :type], 'must be one of: text/css, text/xsl']]
      ],
      'invalid gsub pattern inside selectors' => [
        { selectors: { title: { post_process: [{ name: 'gsub', pattern: '[', replacement: 'x' }] } } },
        [[%i[selectors title pattern], 'Premature end of pattern at [']]
      ]
    }.each do |label, (overrides, expected)|
      it "reports #{label}" do
        expect(described_class.new.call(base.merge(overrides)).errors.map { [_1.path, _1.text] }).to eq(expected)
      end
    end

    it 'surfaces dynamic_params_error as its own message' do
      expect(described_class.new.call(base.merge(dynamic_params_error: 'boom')).errors.map(&:text)).to eq(['boom'])
    end

    it 'requires selectors or auto_source' do
      expect(described_class.new.call(channel: { url: 'https://example.com' }).errors.map(&:text))
        .to eq(["Configuration must include at least 'selectors' or 'auto_source'"])
    end
  end
end
