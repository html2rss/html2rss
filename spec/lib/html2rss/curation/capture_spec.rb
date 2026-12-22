# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Curation::Capture do
  # rubocop:disable RSpec/ExampleLength, RSpec/MultipleMemoizedHelpers, RSpec/NestedGroups -- fixture-driven capture contracts
  let(:url) { 'https://example.com/blog' }

  before do
    allow(Html2rss::Syndication::Discovery).to receive(:best_feed_url).and_return(nil)
  end

  describe 'total_timeout_seconds across the auto fallback chain' do
    let(:empty_page) do
      Html2rss::RequestService::Response.new(
        body: '<html><body><div>empty</div></body></html>', url: Html2rss::Url.from_absolute(url),
        headers: { 'content-type' => 'text/html' }, status: 200
      )
    end
    let(:hops) { [] }

    before do
      allow(Html2rss::Log).to receive(:info)
      allow(Html2rss::RequestService).to receive(:execute) do |ctx, strategy:|
        ctx.budget.consume!
        ctx.budget.effective_timeout_seconds
        hops << strategy
        sleep(1.1) if strategy == :default
        empty_page
      end
    end

    it 'shares one deadline between hops and raises RequestTimedOut', :aggregate_failures do
      expect { described_class.build(url, strategy: :auto, total_timeout_seconds: 1, max_requests: 3) }
        .to raise_error(Html2rss::RequestService::RequestTimedOut)
      expect(hops).to eq(%i[default])
    end
  end

  describe '.build' do
    it 'defaults the strategy to auto' do
      stub_outcome(html_response('<html></html>'), articles: [])
      expect(described_class.build(url)).to be_a(described_class::CaptureResult)
    end

    it 'forwards an explicit strategy' do
      stub_outcome(html_response('<html></html>'), articles: [])
      expect(described_class.build(url, strategy: :default).config[:strategy]).to eq(:default)
    end

    it 'forwards the source url and keyword options', :aggregate_failures do
      page = 'https://example.com/unique-capture'
      stub_outcome(html_response('<html></html>'), articles: [])
      result = described_class.build(page, items_selector: '.card')
      expect(result.config.dig(:channel, :url)).to eq(page)
      expect(result.config.dig(:selectors, :items, :selector)).to eq('.card')
    end

    it 'rejects unknown topics up front and lists the allowed ones', :aggregate_failures do
      expect { described_class.build(url, topics: %w[Satire tech]) }
        .to raise_error(Html2rss::InvalidOption, /Unknown directory topics: Satire\. Allowed: .*sports.*transport/)
    end

    it 'rejects a wrong-case topic' do
      expect { described_class.build(url, topics: %w[Sports]) }
        .to raise_error(Html2rss::InvalidOption, /Unknown directory topics: Sports\./)
    end

    it 'takes the registry id from the url, dropping the query and fragment', :aggregate_failures do
      stub_outcome(html_response('<html></html>'), articles: [])
      config = described_class.build('https://Example.com/List?page=2#top').config
      expect(config[:registry]).to eq(id: 'example.com/list')
    end

    it 'prefers an explicit id' do
      stub_outcome(html_response('<html></html>'), articles: [])
      expect(described_class.build(url, id: 'example.com/blog-en').config[:registry]).to eq(id: 'example.com/blog-en')
    end

    it 'rejects an unusable id with the bundle error', :aggregate_failures do
      %w[Bad_ID a//b ../x].each do |id|
        expect { described_class.build(url, id:) }.to raise_error(Html2rss::FeedsDirectory::InvalidId)
      end
    end

    it 'omits registry when no id can be derived from the url', :aggregate_failures do
      stub_outcome(html_response('<html></html>'), articles: [])
      allow(Html2rss::FeedsDirectory::FeedId).to receive(:default).and_return('')
      config = described_class.build(url).config
      expect(config).not_to have_key(:registry)
      expect(config).not_to have_key(:directory)
    end

    it 'derives the default id from the URL with dot segments resolved', :aggregate_failures do
      stub_outcome(html_response('<html></html>'), articles: [])
      { 'https://example.com/a/../b' => 'example.com/b', 'https://example.com/a/./b' => 'example.com/a/b' }
        .each do |dotted, id|
        expect(described_class.build(dotted).config[:registry]).to eq(id:)
      end
    end

    it 'keeps valid topics' do
      stub_outcome(html_response('<html></html>'), articles: [])
      expect(described_class.build(url, topics: %w[tech]).config.dig(:directory, :topics)).to eq(%w[tech])
    end
  end

  describe 'CaptureResult' do
    subject(:result) do
      described_class::CaptureResult.new(
        config: { channel: { url: 'https://example.com' } }, articles_count: 2, channel_title: 'T',
        has_selectors: false, segment_strategy: :list
      )
    end

    it 'defaults the optional fields', :aggregate_failures do
      expect(result).to have_attributes(
        admission_drops: {}, selected_strategy: nil, inferred_topics: [], native_feed: nil,
        suggested_channel_url: nil, candidates: Html2rss::Curation::Capture::SelectorCandidates.empty, dom_outline: []
      )
      expect(result.native_feed?).to be(false)
    end

    it 'renders the yaml behind the schema modeline unless given' do
      expect(result.yaml).to eq("#{described_class::SCHEMA_MODELINE}\n#{Html2rss::Config.to_yaml(result.config)}")
    end

    it 'keeps explicit yaml, candidates and native feed', :aggregate_failures do
      candidates = { items: [{ selector: 'li' }] }
      explicit = result.with(yaml: 'custom', candidates:, native_feed: 'https://example.com/feed.xml')

      expect(explicit).to have_attributes(yaml: 'custom', candidates:, native_feed: 'https://example.com/feed.xml')
      expect(explicit.native_feed?).to be(true)
    end

    it 'honours explicit values passed to the constructor', :aggregate_failures do
      built = described_class::CaptureResult.new(
        config: {}, articles_count: 1, channel_title: 'T', has_selectors: true, segment_strategy: :cluster,
        yaml: 'y: 1', admission_drops: { a: 1 }, selected_strategy: :default, inferred_topics: %w[tech],
        native_feed: 'f', suggested_channel_url: 'u', candidates: { items: [] }
      )

      expect(built).to have_attributes(
        yaml: 'y: 1', admission_drops: { a: 1 }, selected_strategy: :default, inferred_topics: %w[tech],
        native_feed: 'f', suggested_channel_url: 'u', candidates: { items: [] }, segment_strategy: :cluster
      )
    end
  end

  describe 'items selector derivation' do
    let(:page) { ->(body) { "<html><body>#{body}</body></html>" } }
    let(:card) do
      lambda do |index, tag: 'article', klass: nil, href: "/a#{index}"|
        attrs = klass ? %( class="#{klass}") : ''
        "<#{tag}#{attrs}><h2><a href=\"#{href}\">Title Number #{index} Longer</a></h2>" \
          "<p>Teaser text number #{index} with words</p></#{tag}>"
      end
    end
    let(:articles_for) do
      lambda do |count, host: 'https://example.com', offset: 0|
        (1..count).map do |index|
          Html2rss::Article.new(id: index.to_s, title: "Title Number #{index} Longer",
                                url: Html2rss::Url.from_absolute("#{host}/a#{index + offset}"))
        end
      end
    end
    let(:derive) do
      lambda do |html, articles|
        stub_outcome(html_response(html), articles:)
        result = described_class.new(url).build
        [result.config.dig(:selectors, :items, :selector), result.segment_strategy]
      end
    end
    let(:default_selector) { Html2rss::Selectors::DEFAULT_ITEMS_SELECTOR }

    it 'persists max_pages above 1 as items pagination, and nothing otherwise', :aggregate_failures do
      stub_outcome(html_response(page.call((1..3).map { |i| card.call(i) }.join)), articles: articles_for.call(3))
      pagination = lambda { |**options|
        described_class.new(url, **options).build.config.dig(:selectors, :items, :pagination)
      }

      expect(pagination.call(max_pages: 3)).to eq(max_pages: 3)
      expect(pagination.call(max_pages: 1)).to be_nil
      expect(pagination.call).to be_nil
    end

    it 'classifies links in the page language, as the scrape does', :aggregate_failures do
      allow(Html2rss::AutoSource::Scoring::LinkResolver).to receive(:new).and_call_original
      html = %(<html lang="es-MX"><body>#{(1..3).map { card.call(_1) }.join}</body></html>)
      derive.call(html, articles_for.call(3))

      expect(Html2rss::AutoSource::Scoring::LinkResolver).to have_received(:new)
        .with(anything, vocabulary: be(Html2rss::Vocabulary[:es])).at_least(:once)
    end

    it 'matches segments to articles by exact url', :aggregate_failures do
      html = page.call((1..3).map { card.call(_1) }.join)

      expect(derive.call(html, articles_for.call(3))).to eq(['article', :list])
    end

    it 'falls back to a path-suffix match when the article host differs' do
      html = page.call((1..3).map { card.call(_1) }.join)

      expect(derive.call(html, articles_for.call(3, host: 'https://other.example.net'))).to eq(['article', :list])
    end

    it 'matches a page link when its article adds untracked feed params' do
      html = page.call((1..3).map { card.call(_1) }.join)
      tracked = (1..3).map { Html2rss::Article.new(id: _1.to_s, url: "https://example.com/a#{_1}?wt_mc=feed.atom.item7") }

      expect(derive.call(html, tracked)).to eq(['article', :list])
    end

    it 'matches a page link that adds a placement param the article lacks' do
      html = page.call((1..3).map { card.call(_1, href: "/a#{_1}?pos=top") }.join)

      expect(derive.call(html, articles_for.call(3))).to eq(['article', :list])
    end

    it 'matches a trailing-slash page link and skips articles without a url' do
      html = page.call((1..3).map { card.call(_1, href: "/a#{_1}/") }.join)

      expect(derive.call(html, [Html2rss::Article.new(id: '0'), *articles_for.call(3)])).to eq(['article', :list])
    end

    it 'keeps articles apart when a significant query param differs', :aggregate_failures do
      html = page.call((1..3).map { card.call(_1, href: "/news?id=#{_1}") }.join)
      articles = ->(ids) { ids.map { Html2rss::Article.new(id: _1.to_s, url: "https://example.com/news?id=#{_1}") } }

      expect(derive.call(html, articles.call([1, 2, 3]))).to eq(['article', :list])
      expect(derive.call(html, articles.call([7, 8, 9]))).to eq([default_selector, :default])
    end

    it 'derives the item containers of a page whose articles come from its tracked native feed', :aggregate_failures do
      page_url = 'https://www.example.com/news/'
      html = File.read(File.expand_path('../../../fixtures/capture/tracked_feed_links.html', __dir__),
                       encoding: Encoding::UTF_8)
      hrefs = Nokogiri::HTML5(html).css('article a[href]').map { _1['href'] }.uniq
      articles = hrefs.each_with_index.map do |href, index|
        Html2rss::Article.new(id: index.to_s, url: "#{Html2rss::Url.resolve_web(href, page_url)}?wt_mc=feed.atom.item7")
      end
      stub_outcome(html_response(html, page_url:), articles:, url: page_url)

      result = described_class.new(page_url).build
      selector = result.candidates[:items].first[:selector]

      expect(result.segment_strategy).not_to eq(:default)
      expect(Nokogiri::HTML5(html).css(selector).size).to eq(Nokogiri::HTML5(html).css('article').size)
    end

    it 'needs two matched segments', :aggregate_failures do
      html = page.call((1..3).map { card.call(_1) }.join)

      expect(derive.call(html, articles_for.call(1))).to eq([default_selector, :default])
      expect(derive.call(html, articles_for.call(2))).to eq(['article', :list])
    end

    it 'falls back to the default selector when no article matches' do
      html = page.call((1..3).map { card.call(_1) }.join)

      expect(derive.call(html, articles_for.call(3, offset: 50))).to eq([default_selector, :default])
    end

    it 'drafts auto_source rather than a default selector that reads nothing off links without an href' do
      html = page.call((1..2).map { card.call(_1, href: '') }.join)

      expect(derive.call(html, articles_for.call(2))).to eq([nil, :auto_source])
    end

    {
      'a wrapping section path' =>
        [->(cards) { "<div><section>#{cards}</section></div>" }, 'section > article', 'article', nil],
      'a shared class' => [nil, 'article.card', 'article', 'card'],
      'divs inside divs' => [->(cards) { "<div><div>#{cards}</div></div>" }, 'div', 'div', nil],
      'list items' => [->(cards) { "<ul>#{cards}</ul>" }, 'ul > li', 'li', nil]
    }.each do |label, (wrap, expected, tag, klass)|
      it "derives the selector for #{label}" do
        cards = (1..3).map { |index| card.call(index, tag:, klass:) }.join
        html = page.call(wrap ? wrap.call(cards) : cards)

        expect(derive.call(html, articles_for.call(3))).to eq([expected, :list])
      end
    end

    it 'unions distinct root tags', :aggregate_failures do
      html = page.call("<main>#{card.call(1)}#{card.call(2, tag: 'section')}#{card.call(3)}</main>")

      expect(derive.call(html, articles_for.call(3))).to eq(['article, section', :list])
    end

    it 'keeps wrapping anchors with media as item roots' do
      body = (1..3).map do |index|
        %(<a href="/a#{index}"><img src="x.png"><span>Title Number #{index} Longer</span>) +
          %(<p>Teaser text number #{index} with words</p></a>)
      end.join

      expect(derive.call(page.call(body), articles_for.call(3))).to eq(['a', :list])
    end

    it 'derives list items around bare anchors' do
      body = "<ul>#{(1..3).map { %(<li><a href="/a#{_1}">Title Number #{_1} Longer</a></li>) }.join}</ul>"

      expect(derive.call(page.call(body), articles_for.call(3))).to eq(['ul > li', :list])
    end

    it 'keeps headings without a usable card parent as item roots' do
      body = (1..3).map do |index|
        %(<h3><a href="/a#{index}">Title Number #{index} Longer</a></h3><p>Teaser text number #{index}</p>)
      end.join

      expect(derive.call(page.call(%(<div class="x">#{body}</div>)), articles_for.call(3))).to eq(['h3', :list])
    end

    it 'uses the alphabetically first class shared by every root' do
      body = (1..3).map { card.call(_1, tag: 'div', klass: "c k#{_1}") }.join

      expect(derive.call(page.call("<main>#{body}</main>"), articles_for.call(3))).to eq(['div.c', :list])
    end

    it 'picks the alphabetically first plain css identifier among the classes every root shares' do
      shared = '[&_a]:x-2 card md:p-4 box 9col tile'
      body = (1..3).map { card.call(_1, tag: 'div', klass: _1 == 3 ? "zeta #{shared} alpha" : shared) }.join

      expect(derive.call(page.call("<main>#{body}</main>"), articles_for.call(3))).to eq(['div.box', :list])
    end
  end

  describe '#build' do
    context 'when outlining the page for selector hints' do
      let(:cards) do
        items = (1..3).map { |i| %(<article><h2><a href="/a#{i}">Title Number #{i} Longer</a></h2></article>) }
        "<html><body>#{items.join}</body></html>"
      end
      let(:articles_at) do
        lambda do |path|
          (1..3).map do |i|
            Html2rss::Article.new(id: i.to_s, title: "Title Number #{i} Longer",
                                  url: Html2rss::Url.from_absolute("https://example.com/#{path}#{i}"))
          end
        end
      end

      it 'outlines the page when its articles match no segment', :aggregate_failures do
        stub_outcome(html_response(cards), articles: articles_at.call('elsewhere'))
        result = described_class.new(url).build

        expect(result).to have_attributes(segment_strategy: :default, articles_count: 3)
        expect(result.dom_outline.first).to include(selector: 'article', count: 3, sample: 'Title Number 1 Longer',
                                                    href: '/a1')
      end

      it 'leaves the outline empty when an items candidate was derived' do
        stub_outcome(html_response(cards), articles: articles_at.call('a'))

        expect(described_class.new(url).build.dom_outline).to eq([])
      end
    end

    context 'when inferring directory topics from the url and title' do
      before { stub_outcome(html_response('<html></html>'), articles: []) }

      {
        'tech' => %w[tech],
        'developer' => %w[tech],
        'software' => %w[tech],
        'cloud' => %w[tech],
        'api' => %w[tech],
        'compute' => %w[tech],
        'ai' => %w[tech],
        'data' => %w[tech],
        'model' => %w[tech],
        'hardware' => %w[tech],
        'cyber' => %w[tech],
        'security' => %w[security],
        'vulnerab' => %w[security],
        'advis' => %w[security],
        'threat' => %w[security],
        'breach' => %w[security],
        'cve' => %w[security],
        'cert' => %w[security],
        'patch' => %w[security],
        'science' => %w[science],
        'space' => %w[science],
        'astron' => %w[science],
        'physics' => %w[science],
        'bio' => %w[science],
        'research' => %w[science],
        'institut' => %w[science],
        'discover' => %w[science],
        'nature' => %w[science],
        'energy' => %w[energy],
        'wind' => %w[energy],
        'solar' => %w[energy],
        'power' => %w[energy],
        'grid' => %w[energy],
        'renewab' => %w[energy],
        'oil' => %w[energy],
        'gas' => %w[energy],
        'hydro' => %w[energy],
        'financ' => %w[finance],
        'bank' => %w[finance],
        'invest' => %w[finance],
        'monetary' => %w[finance],
        'market' => %w[finance],
        'regulat' => %w[finance],
        'treasury' => %w[finance],
        'econom' => %w[finance],
        'govern' => %w[civic],
        'policy' => %w[civic],
        'council' => %w[civic],
        'parliament' => %w[civic],
        'court' => %w[civic],
        'treaty' => %w[civic],
        'public' => %w[civic],
        'climat' => %w[environment],
        'environ' => %w[environment],
        'planet' => %w[environment],
        'sustainab' => %w[tech environment],
        'carbon' => %w[environment],
        'ecolog' => %w[environment],
        'earth' => %w[environment],
        'consum' => %w[consumer],
        'recall' => %w[consumer],
        'safety' => %w[consumer],
        'rating' => %w[consumer],
        'test' => %w[consumer],
        'product' => %w[consumer],
        'travel' => %w[travel],
        'touris' => %w[travel],
        'destination' => %w[travel],
        'trip' => %w[travel],
        'flight' => %w[travel],
        'hotel' => %w[travel],
        'transit' => %w[travel],
        'rail' => %w[tech travel],
        'sport' => %w[sports],
        'olympic' => %w[sports],
        'racing' => %w[sports],
        'football' => %w[sports],
        'soccer' => %w[sports],
        'tennis' => %w[sports],
        'game' => %w[sports],
        'health' => %w[health],
        'medic' => %w[health],
        'pharma' => %w[health],
        'hospital' => %w[health],
        'disease' => %w[health],
        'patient' => %w[health],
        'educat' => %w[education],
        'universit' => %w[education],
        'school' => %w[education],
        'student' => %w[education],
        'academi' => %w[education],
        'learn' => %w[education],
        'transport' => %w[sports transport],
        'traffic' => %w[transport],
        'automotive' => %w[transport],
        'vehicle' => %w[transport],
        'train' => %w[tech transport],
        'bus' => %w[transport],
        'zzz' => %w[news]
      }.each do |keyword, topics|
        it "maps #{keyword.inspect} to #{topics.join('+')}" do
          result = described_class.new('https://example.net/x', title: keyword, directory: true).build
          expect(result.inferred_topics).to eq(topics)
        end
      end

      it 'names only directory topics' do
        expect(described_class::TOPIC_PATTERNS.keys - Html2rss::Config::Validator::DIRECTORY_TOPICS.to_a).to eq([])
      end

      it 'matches case-insensitively against the url as well as the title', :aggregate_failures do
        result = described_class.new('https://example.net/SOLAR', title: 'zzz', directory: true).build
        expect(result.inferred_topics).to eq(%w[energy])
        expect(result.config.dig(:directory, :topics)).to eq(%w[energy])
      end

      it 'prefers explicit topics over inference' do
        result = described_class.new('https://example.net/solar', topics: %w[jobs]).build
        expect(result.inferred_topics).to eq(%w[jobs])
      end

      it 'invents no topics or summary unless directory metadata is asked for', :aggregate_failures do
        result = described_class.new('https://example.net/solar', title: 'Solar').build
        expect(result.inferred_topics).to eq([])
        expect(result.config).not_to have_key(:directory)
      end

      it 'treats explicit topics or summary as asking for directory metadata', :aggregate_failures do
        expect(described_class.new('https://example.net/x', title: 'T', summary: 'S').build.config[:directory])
          .to eq(topics: %w[news], title: 'T', summary: 'S')
        expect(described_class.new('https://example.net/x', title: 'T', directory: false, topics: %w[tech]).build
                 .config[:directory]).to eq(topics: %w[tech], title: 'T', summary: 'T updates and announcements.')
      end
    end

    it 'asks Syndication::Discovery for native feed preference with a session', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      response = html_response(File.read('spec/fixtures/local_feed_test.html'))
      articles = Html2rss::AutoSource.new(response, Html2rss::AutoSource::DEFAULT_CONFIG, vocabulary: Html2rss::Vocabulary[nil]).articles
      stub_outcome(response, articles:)
      feed = Html2rss::Url.from_absolute('https://example.com/feed.xml')
      allow(Html2rss::Syndication::Discovery).to receive(:best_feed_url).and_return(feed)

      result = described_class.new(url).build
      expect(result.native_feed).to eq(feed.to_s)
      expect(Html2rss::Syndication::Discovery).to have_received(:best_feed_url).with(
        hash_including(
          page_url: response.url,
          request_session: kind_of(Html2rss::RequestSession)
        )
      )
    end

    context 'with explicit options' do
      subject(:result) do
        stub_outcome(
          html_response('<html><head><title>Page Title</title></head></html>'),
          articles: [], admission_drops: { a: 1 }, selected_strategy: :browserless
        )
        described_class.new(
          url, strategy: :default, items_selector: '.card', topics: %w[jobs tech culture], title: 'Custom Title',
               summary: 'S' * 200, force: true, enhance: false, limit: 9, max_redirects: 7, max_requests: 4
        ).build
      end

      it 'forwards request controls and hints to the pipeline', :aggregate_failures do
        result

        expect(Html2rss::FeedPipeline).to have_received(:new).with(
          hash_including(
            strategy: :default,
            request: hash_including(max_redirects: 7, max_requests: 4),
            auto_source: hash_including(limit: 9),
            selectors: { items: { selector: '.card', enhance: true } },
            channel: hash_including(url:)
          )
        )
      end

      it 'emits the exact config and result fields', :aggregate_failures do
        expect(result.config).to eq(
          registry: { id: 'example.com/blog' },
          directory: { topics: %w[jobs tech], title: 'Custom Title', summary: 'S' * 160 },
          channel: { url:, title: 'Custom Title', time_zone: 'UTC' },
          selectors: { items: { selector: '.card', enhance: false } },
          strategy: :browserless,
          request: { max_redirects: 7, max_requests: 4 }
        )
        expect(result).to have_attributes(
          articles_count: 0, channel_title: 'Custom Title', has_selectors: true, segment_strategy: :hint,
          admission_drops: { a: 1 }, selected_strategy: :browserless, inferred_topics: %w[jobs tech culture],
          native_feed: nil, suggested_channel_url: nil
        )
      end

      it 'renders the yaml from the config behind the schema modeline' do
        expect(result.yaml).to eq("#{described_class::SCHEMA_MODELINE}\n#{Html2rss::Config.to_yaml(result.config)}")
      end

      it 'skips native feed discovery when forced' do
        result

        expect(Html2rss::Syndication::Discovery).not_to have_received(:best_feed_url)
      end
    end

    context 'with default options on an html page' do
      subject(:result) { described_class.new(url, strategy:).build }

      let(:strategy) { :auto }
      let(:selected) { nil }

      before do
        stub_outcome(html_response('<html><head><title>Page Title</title></head></html>'), articles: [],
                                                                                           selected_strategy: selected)
      end

      it 'derives the id, title and default selector', :aggregate_failures do
        expect(result.config).to eq(
          registry: { id: 'example.com/blog' },
          channel: { url:, title: 'Page Title', time_zone: 'UTC' },
          selectors: { items: { selector: Html2rss::Selectors::DEFAULT_ITEMS_SELECTOR, enhance: true } }
        )
        expect(result).to have_attributes(segment_strategy: :default, admission_drops: {}, selected_strategy: nil)
      end

      it 'passes the page body to native feed discovery', :aggregate_failures do
        result

        expect(Html2rss::Syndication::Discovery).to have_received(:best_feed_url).with(
          page_url: Html2rss::Url.from_absolute(url), request_session: kind_of(Html2rss::RequestSession),
          parsed_body: kind_of(Nokogiri::HTML5::Document), html: a_string_including('Page Title')
        )
      end

      context 'when a concrete strategy was requested' do
        let(:strategy) { :default }

        it 'stamps it on the config' do
          expect(result.config[:strategy]).to eq(:default)
        end
      end

      context 'when the pipeline selected a strategy' do
        let(:selected) { :browserless }

        it 'stamps the selected strategy over the requested one' do
          expect(result.config[:strategy]).to eq(:browserless)
        end
      end

      it 'does not stamp the auto strategy' do
        expect(result.config).not_to have_key(:strategy)
      end
    end

    context 'when the page is not html' do
      subject(:result) { described_class.new(url).build }

      before do
        stub_outcome(html_response('{}', content_type: 'application/json'), articles: [])
      end

      it 'emits no selectors and discovers with a nil parsed body', :aggregate_failures do
        expect(result.config).not_to have_key(:selectors)
        expect(result).to have_attributes(has_selectors: false, segment_strategy: nil)
        expect(Html2rss::Syndication::Discovery).to have_received(:best_feed_url).with(hash_including(parsed_body: nil))
      end
    end

    context 'when the title cannot be derived' do
      before do
        stub_outcome(html_response('<html></html>'), articles: [])
        allow(Html2rss::Channel).to receive(:from_response).and_raise(Html2rss::Error, 'no channel')
      end

      it 'omits the channel title', :aggregate_failures do
        result = described_class.new(url).build

        expect(result.channel_title).to be_nil
        expect(result.config[:channel]).to eq(url:, time_zone: 'UTC')
      end

      it 'titles a requested directory entry with the id', :aggregate_failures do
        config = described_class.new(url, directory: true).build.config

        expect(config[:registry]).to eq(id: 'example.com/blog')
        expect(config[:directory]).to include(title: 'example.com/blog')
      end

      it 'omits the directory entry when no id is usable either', :aggregate_failures do
        allow(Html2rss::FeedsDirectory::FeedId).to receive(:default).and_return('')
        config = described_class.build('https://example.com/blog').config

        expect(config).not_to have_key(:registry)
        expect(config).not_to have_key(:directory)
      end

      it 'drops the nil title from requested directory metadata' do
        allow(Html2rss::FeedsDirectory::FeedId).to receive(:default).and_return('')
        config = described_class.build('https://example.com/blog', topics: %w[tech]).config

        expect(config[:directory]).to eq(topics: %w[tech], summary: ' updates and announcements.')
      end
    end

    context 'when the title derivation raises a contract error' do
      before do
        stub_outcome(html_response('<html></html>'), articles: [])
        allow(Html2rss::Channel).to receive(:from_response).and_raise(Html2rss::RequestService::Context::InvalidError)
      end

      it 'propagates instead of omitting the title' do
        expect { described_class.new(url).build }.to raise_error(Html2rss::ContractError)
      end
    end

    context 'when native feed discovery fails' do
      before do
        stub_outcome(html_response('<html></html>'), articles: [])
        allow(Html2rss::Syndication::Discovery).to receive(:best_feed_url).and_raise(Html2rss::Error, 'boom')
      end

      it 'treats it as no native feed', :aggregate_failures do
        result = described_class.new(url).build

        expect(result.native_feed).to be_nil
        expect(result.native_feed?).to be(false)
      end
    end

    context 'when native feed discovery raises a contract error' do
      before do
        stub_outcome(html_response('<html></html>'), articles: [])
        allow(Html2rss::Syndication::Discovery).to receive(:best_feed_url).and_raise(Html2rss::RequestService::Context::InvalidError)
      end

      it 'propagates instead of treating it as no native feed' do
        expect { described_class.new(url).build }.to raise_error(Html2rss::ContractError)
      end
    end

    context 'when native feed discovery finds none' do
      before do
        stub_outcome(html_response('<html></html>'), articles: [])
        allow(Html2rss::Syndication::Discovery).to receive(:best_feed_url).and_return(nil)
      end

      it 'has no native feed' do
        expect(described_class.new(url).build.native_feed).to be_nil
      end
    end

    describe 'enhance defaulting' do
      before { stub_outcome(html_response('<html></html>'), articles: [], admission_drops: { duplicate_url: 8 }) }

      it 'keeps enhance on whatever the admission drops, since the YAML has no field selectors' do
        expect(described_class.new(url).build.config.dig(:selectors, :items, :enhance)).to be(true)
      end

      it 'turns enhance off only when the caller asks' do
        expect(described_class.new(url, enhance: false).build.config.dig(:selectors, :items, :enhance)).to be(false)
      end
    end

    describe 'suggested channel url' do
      let(:response_url) { url }
      let(:target) { Html2rss::FeedPipeline::ScrapeTarget.new(entry_url: entry, effective_url: effective) }
      let(:entry) { url }
      let(:effective) { url }

      before do
        stub_outcome(html_response('<html></html>', page_url: response_url), articles: [], scrape_target: target)
      end

      it 'is nil when nothing moved' do
        expect(described_class.new(url).build.suggested_channel_url).to be_nil
      end

      context 'when the scrape target moved to another document' do
        let(:effective) { 'https://example.com/blog/list' }

        it 'suggests the effective url' do
          expect(described_class.new(url).build.suggested_channel_url).to eq('https://example.com/blog/list')
        end
      end

      context 'when only the fetched response url moved' do
        let(:response_url) { 'https://example.com/moved' }

        it 'suggests the final response url' do
          expect(described_class.new(url).build.suggested_channel_url).to eq('https://example.com/moved')
        end
      end

      context 'when the response url differs only by fragment' do
        let(:response_url) { 'https://example.com/blog#top' }

        it 'is nil' do
          expect(described_class.new(url).build.suggested_channel_url).to be_nil
        end
      end

      context 'when the url cannot be parsed' do
        it 'is nil' do
          expect(described_class.new('not a url').build.suggested_channel_url).to be_nil
        end
      end
    end

    context 'with request limits' do
      before { stub_outcome(html_response('<html></html>'), articles: []) }

      it 'emits explicit limits into the draft request, nothing else of the request hash', :aggregate_failures do
        result = described_class.new(url, max_redirects: 8, max_requests: 4,
                                          request: { botasaurus: { caller: 'x' } }).build

        expect(result.config[:request]).to eq(max_redirects: 8, max_requests: 4)
        expect(result.yaml).to include('max_redirects: 8')
      end

      it 'does not emit defaults' do
        expect(described_class.new(url).build.config).not_to have_key(:request)
      end

      it 'keeps a request-hash local_file_path out of the draft' do
        config = described_class.new(url, request: { local_file_path: '/tmp/x.html' }).build.config

        expect(config).not_to have_key(:request)
      end

      it 'keeps limits next to the local file path' do
        config = described_class.new(url, local_file_path: '/tmp/page.html', max_requests: 3).build.config

        expect(config[:request]).to eq(max_requests: 3, local_file_path: '/tmp/page.html')
      end

      it 'makes the limits reach the request a test of the draft runs', :aggregate_failures do
        draft = described_class.new(url, max_redirects: 8, max_requests: 4).build.config
        config = Html2rss::Config.from_hash(draft)

        expect(config).to have_attributes(max_redirects: 8, max_requests: 4)
        expect(config.explicit_max_requests?).to be(true)
      end
    end

    context 'with a local file' do
      before { stub_outcome(html_response('<html></html>'), articles: []) }

      it 'passes the local file request to the pipeline and the config', :aggregate_failures do
        result = described_class.new(url, local_file_path: '/tmp/page.html').build

        expect(Html2rss::FeedPipeline).to have_received(:new).with(
          hash_including(strategy: :local_file, request: hash_including(local_file_path: '/tmp/page.html'))
        )
        expect(result.config).to include(strategy: :local_file, request: { local_file_path: '/tmp/page.html' })
      end
    end

    context 'with a list fixture that shares an item class' do
      subject(:result) do
        response = html_response(File.read('spec/fixtures/local_feed_test.html'))
        articles = Html2rss::AutoSource.new(response, Html2rss::AutoSource::DEFAULT_CONFIG, vocabulary: Html2rss::Vocabulary[nil]).articles
        stub_outcome(response, articles:)
        described_class.new(url).build
      end

      it 'emits items+enhance only and channel title', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- fixture contract
        expect(result.articles_count).to eq(3)
        expect(result.has_selectors).to be true
        expect(result.segment_strategy).to eq(:list)
        expect(result.config[:selectors]).to eq(
          items: { selector: 'div.item', enhance: true }
        )
        expect(result.config[:channel]).to include(url:, title: a_string_matching(/\S/), time_zone: 'UTC')
        expect(result.config[:registry]).to eq(id: 'example.com/blog')
        expect(result.config).not_to have_key(:directory)
        expect(result.yaml).to include('# yaml-language-server')
        expect(result.channel_title).to eq(result.config.dig(:channel, :title))
        expect(result.candidates[:items].first).to include(
          selector: 'div.item', enhance: true, sample: 'First Post Item'
        )
        expect(result.candidates[:title]).to include(hash_including(selector: 'h2'))
        expect(result.candidates[:link]).to include(hash_including(selector: a_string_matching(/a/)))
        expect(result.candidates[:items].map { |c| c[:selector] }).not_to include(
          Html2rss::Selectors::DEFAULT_ITEMS_SELECTOR
        )
      end

      it 'lists per-item buckets whose first entry mirrors the top-level buckets', :aggregate_failures do
        first = result.candidates[:candidates_by_item].first
        expect(first).to include(selector: 'div.item', title: result.candidates[:title])
        expect(first).to include(link: result.candidates[:link], published: result.candidates[:published])
      end
    end

    context 'when HTML is labeled unknown/unknown' do
      subject(:result) do
        response = html_response(File.read('spec/fixtures/local_feed_test.html'),
                                 content_type: 'unknown/unknown')
        articles = Html2rss::AutoSource.new(response, Html2rss::AutoSource::DEFAULT_CONFIG, vocabulary: Html2rss::Vocabulary[nil]).articles
        stub_outcome(response, articles:)
        described_class.new(url).build
      end

      it 'derives selectors from sniffed HTML', :aggregate_failures do
        expect(result.has_selectors).to be true
        expect(result.config[:selectors]).to eq(items: { selector: 'div.item', enhance: true })
      end
    end

    {
      'drops leading html/body/div' => [
        <<~HTML,
          <html><body><div><main><section>
            <article><h2><a href="/a1">Article One Title</a></h2></article>
            <article><h2><a href="/a2">Article Two Title</a></h2></article>
            <article><h2><a href="/a3">Article Three Title</a></h2></article>
          </section></main></div></body></html>
        HTML
        'main > section > article'
      ],
      'keeps mid-path div after trim' => [
        <<~HTML,
          <html><body><main>
            <div>
              <article><h2><a href="/x1">Card One Here Longer</a></h2><p>more text here for item</p></article>
              <article><h2><a href="/x2">Card Two Here Longer</a></h2><p>more text here for item</p></article>
              <article><h2><a href="/x3">Card Three Here Longer</a></h2><p>more text here for item</p></article>
            </div>
          </main></body></html>
        HTML
        'main > div > article'
      ],
      'keeps a single remaining segment' => [
        <<~HTML,
          <html><body>
            <section><h2><a href="/s1">Section One Item</a></h2></section>
            <section><h2><a href="/s2">Section Two Item</a></h2></section>
            <section><h2><a href="/s3">Section Three Item</a></h2></section>
          </body></html>
        HTML
        'section'
      ]
    }.each do |label, (html, expected_items_selector)|
      # rubocop:disable-next RSpec/ExampleLength -- AutoSource + stub + selector assert
      it "trims items path: #{label}" do
        response = html_response(html)
        articles = Html2rss::AutoSource.new(response, Html2rss::AutoSource::DEFAULT_CONFIG, vocabulary: Html2rss::Vocabulary[nil]).articles
        stub_outcome(response, articles:)

        expect(described_class.new(url).build.config.dig(:selectors, :items)).to eq(
          selector: expected_items_selector, enhance: true
        )
      end
    end

    it 'lifts heading-link item roots to the research card', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      html = <<~HTML
        <html><body>
          <article class="research-card">
            <h3><a href="/pub/1">Title of the first publication about research</a></h3>
            <p>Sibling teaser about the first research paper with extra words.</p>
          </article>
          <article class="research-card">
            <h3><a href="/pub/2">Title of the second publication about research</a></h3>
            <p>Sibling teaser about the second research paper with extra words.</p>
          </article>
        </body></html>
      HTML
      response = html_response(html)
      articles = Html2rss::AutoSource.new(response, Html2rss::AutoSource::DEFAULT_CONFIG, vocabulary: Html2rss::Vocabulary[nil]).articles
      stub_outcome(response, articles:)

      items = described_class.new(url).build.config.dig(:selectors, :items)
      expect(items[:enhance]).to be true
      expect(items[:selector]).to eq('article.research-card')
    end

    it 'lifts list-strategy heading roots to the enclosing research card', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      html = <<~HTML
        <html><body>
          <article class="research-card">
            <h3><a href="/pub/1">Title of the first publication about research</a></h3>
            <p>Sibling teaser about the first research paper with extra words.</p>
          </article>
          <article class="research-card">
            <h3><a href="/pub/2">Title of the second publication about research</a></h3>
            <p>Sibling teaser about the second research paper with extra words.</p>
          </article>
        </body></html>
      HTML
      response = html_response(html)
      articles = Html2rss::AutoSource.new(response, Html2rss::AutoSource::DEFAULT_CONFIG, vocabulary: Html2rss::Vocabulary[nil]).articles
      stub_outcome(response, articles:)

      allow(Html2rss::AutoSource::Segmenter).to receive(:call) do |sst, strategy:, **|
        next [] unless strategy == :list

        sst.index.each_node.select { |node| node.name.to_s == 'h3' }.map do |heading|
          anchor = heading.children.find { |child| child.name.to_s == 'a' }
          instance_double(Html2rss::AutoSource::Segment, primary_link: anchor, root_node: heading)
        end
      end

      items = described_class.new(url).build.config.dig(:selectors, :items)
      expect(items[:enhance]).to be true
      expect(items[:selector]).to eq('article.research-card')
    end

    context 'when lifting list-strategy heading roots with a stubbed segmenter' do
      let(:card) do
        <<~HTML
          <article class="research-card">
            <h3><a href="/pub/1">Title of the first publication about research</a></h3>
            <p>Sibling teaser about the first research paper with extra words.</p>
          </article>
        HTML
      end
      let(:second_card) { card.gsub('/pub/1', '/pub/2').gsub('first', 'second') }
      let(:articles) do
        response = html_response("<html><body>#{card}#{second_card}</body></html>")
        Html2rss::AutoSource.new(response, Html2rss::AutoSource::DEFAULT_CONFIG, vocabulary: Html2rss::Vocabulary[nil]).articles
      end
      let(:stub_roots) do
        lambda do |body, extra_tag = nil, duplicate: false|
          stub_outcome(html_response("<html><body>#{body}</body></html>"), articles:)
          allow(Html2rss::AutoSource::Segmenter).to receive(:call) do |sst, strategy:, **|
            next [] unless strategy == :list

            roots = sst.index.each_node.select { |node| [extra_tag, 'h3'].include?(node.name.to_s) }
            roots += roots if duplicate
            roots.map do |root|
              anchor = root.children.find { |child| child.name.to_s == 'a' } || root.children.first.children.first
              instance_double(Html2rss::AutoSource::Segment, primary_link: anchor, root_node: root)
            end
          end
        end
      end
      let(:selector) { described_class.new(url).build.config.dig(:selectors, :items, :selector) }

      it 'lifts structurally identical heading roots independently' do
        stub_roots.call(card + second_card)

        expect(selector).to eq('article.research-card')
      end

      it 'raises when a segment root has no live index' do
        stub_outcome(html_response('<html><body></body></html>'), articles:)
        segments = %w[/pub/1 /pub/2].map do |href|
          build_segment(root: build_node(name: :h3), link: build_node(name: :a, href:), position: 0)
        end
        allow(Html2rss::AutoSource::Segmenter).to receive(:call).and_return(segments)

        expect { selector }.to raise_error(Html2rss::Html::SST::Index::InvalidError)
      end

      it 'stops at a wrapper holding several roots' do
        stub_roots.call("<div class=\"grid\">#{card}#{second_card}</div>")

        expect(selector).to eq('article.research-card')
      end

      it 'counts duplicate segments on one node as a single root' do
        stub_roots.call(card + second_card, nil, duplicate: true)

        expect(selector).to eq('article.research-card')
      end

      context 'when the roots are identical copies of one card' do
        # Both copies link /pub/1, so the selector side reads one article per URL: keep one auto-source article so
        # the draft stays on selectors and the wrapper lift is what the example asserts.
        let(:articles) { super().first(1) }

        it 'stops at a wrapper holding several structurally identical roots' do
          stub_roots.call("<div class=\"grid\">#{card * 2}</div>")

          expect(selector).to eq('article.research-card')
        end
      end

      it 'keeps lifting through nested wrappers until a stop tag' do
        wrapped = "<section class=\"outer\">#{card}</section><section class=\"outer\">#{second_card}</section>"
        stub_roots.call(wrapped)

        expect(selector).to eq('section.outer')
      end

      it 'does not lift out of a utility landmark' do
        slot = ->(inner) { %(<div class="slot"><aside>#{inner}</aside></div>) }
        landmarked = slot.call(card) + slot.call(second_card)
        stub_roots.call(landmarked)

        expect(selector).to eq('article.research-card')
      end

      it 'stops at an ancestor that is itself another root' do
        stub_roots.call("#{card}#{second_card}", 'article')

        expect(selector).not_to eq('article.research-card')
      end
    end

    it 'keeps Equinor-style wrapping anchors as the item root', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      html = <<~HTML
        <html><body>
          <a href="/news/one">
            <h2>Equinor starts first offshore wind project</h2>
            <p>The project will add capacity to the North Sea grid this decade.</p>
          </a>
          <a href="/news/two">
            <h2>Equinor starts second offshore wind project</h2>
            <p>The project will add capacity to the North Sea grid this decade.</p>
          </a>
        </body></html>
      HTML
      response = html_response(html)
      articles = Html2rss::AutoSource.new(response, Html2rss::AutoSource::DEFAULT_CONFIG, vocabulary: Html2rss::Vocabulary[nil]).articles
      stub_outcome(response, articles:)

      items = described_class.new(url).build.config.dig(:selectors, :items)
      expect(items[:enhance]).to be true
      expect(items[:selector]).to eq('a')
    end

    context 'when the document normalizes to nothing' do
      subject(:result) { described_class.new(url).build }

      let(:articles) do
        [
          Html2rss::Article.new(url: Html2rss::Url.from_absolute("#{url}/1"), title: 'One Two Three', id: '1'),
          Html2rss::Article.new(url: Html2rss::Url.from_absolute("#{url}/2"), title: 'Two Three Four', id: '2')
        ]
      end

      before do
        response = html_response('<html><body></body></html>')
        stub_outcome(response, articles:)
        allow(Html2rss::Html::SST::Normalizer).to receive(:call).and_return(nil)
      end

      it 'drafts auto_source: the default selector reads nothing off a document that normalizes to nothing',
         :aggregate_failures do
        expect(result.config).to include(auto_source: {})
        expect(result.config).not_to have_key(:selectors)
        expect(result).to have_attributes(has_selectors: false, segment_strategy: :auto_source)
        expect(Html2rss::MCP::Outcome.capture(result:, requested_strategy: 'auto').next_step.name).to eq(:test)
      end
    end

    it 'analyzes a local file when local_file_path is provided', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- local overlay contract
      path = File.expand_path('spec/fixtures/local_feed_test.html')
      result = described_class.build(url, strategy: :local_file, local_file_path: path)

      expect(result.articles_count).to eq(3)
      expect(result.config.dig(:selectors, :items)).to eq(selector: 'div.item', enhance: true)
      expect(result.config[:strategy]).to eq(:local_file)
      expect(result.config.dig(:request, :local_file_path)).to eq(path)
    end

    it 'round-trips local capture config through Html2rss.feed', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- capture→feed contract
      path = File.expand_path('spec/fixtures/local_feed_test.html')
      config = described_class.build(url, strategy: :local_file, local_file_path: path).config

      expect(config[:strategy]).to eq(:local_file)
      expect(config.dig(:request, :local_file_path)).to eq(path)
      expect(config.dig(:selectors, :items, :enhance)).to be true

      feed = Html2rss.feed(config)
      expect(feed).to be_a(RSS::Rss)
      expect(feed.items.size).to be >= 1
    end

    it 'emits hint selector with enhance when items_selector is given', :aggregate_failures do
      stub_outcome(html_response('<html><body></body></html>'), articles: [])

      result = described_class.new(url, items_selector: '.card').build
      expect(result.config[:selectors]).to eq(items: { selector: '.card', enhance: true })
      expect(result.segment_strategy).to eq(:hint)
      expect(result.has_selectors).to be true
    end

    # rubocop:disable-next RSpec/ExampleLength -- empty HTML still gets the default, next_step stops
    it 'emits the default items selector when HTML has no articles', :aggregate_failures do
      stub_outcome(html_response('<html><body></body></html>'), articles: [])

      result = described_class.new(url).build
      expect(result.config[:selectors]).to eq(
        items: { selector: Html2rss::Selectors::DEFAULT_ITEMS_SELECTOR, enhance: true }
      )
      expect(result.segment_strategy).to eq(:default)
      expect(result.candidates).to eq(Html2rss::Curation::Capture::SelectorCandidates.empty)
      expect(Html2rss::MCP::Outcome.capture(result:, requested_strategy: 'auto').next_step.name).to eq(:stop)
    end

    # rubocop:disable-next RSpec/ExampleLength -- JSON response must not inherit the HTML default
    it 'omits selectors for a non-HTML response', :aggregate_failures do
      response = html_response('[]', content_type: 'application/json')
      article = Html2rss::Article.new(
        url: Html2rss::Url.from_absolute("#{url}/1"), title: 'One Two Three', id: '1'
      )
      stub_outcome(response, articles: [article])

      result = described_class.new(url).build
      expect(result.config[:selectors]).to be_nil
      expect(result.has_selectors).to be false
      expect(result.candidates).to eq(Html2rss::Curation::Capture::SelectorCandidates.empty)
    end

    it 'stamps selected_strategy into config when AutoStrategy chose a concrete strategy' do
      response = html_response(File.read('spec/fixtures/local_feed_test.html'))
      articles = Html2rss::AutoSource.new(response, Html2rss::AutoSource::DEFAULT_CONFIG, vocabulary: Html2rss::Vocabulary[nil]).articles
      stub_outcome(response, articles:, selected_strategy: :botasaurus)

      expect(described_class.new(url).build.config[:strategy]).to eq(:botasaurus)
    end

    # rubocop:disable-next RSpec/ExampleLength -- quality-gate miss emits default and test next_step
    it 'emits the default items selector when too few matches', :aggregate_failures do
      html = <<~HTML
        <html><body>
          <article><h2><a href="/only">Only One Article Title</a></h2></article>
        </body></html>
      HTML
      article = Html2rss::Article.new(
        url: Html2rss::Url.from_absolute("#{url}/only"), title: 'Only One Article Title', id: '1'
      )
      stub_outcome(html_response(html), articles: [article])

      result = described_class.new(url).build
      expect(result.has_selectors).to be true
      expect(result.segment_strategy).to eq(:default)
      expect(result.config.dig(:selectors, :items, :selector)).to eq(Html2rss::Selectors::DEFAULT_ITEMS_SELECTOR)
      expect(result.candidates[:items]).to be_empty
      expect(result.candidates[:items].map { |c| c[:selector] }).not_to include(
        Html2rss::Selectors::DEFAULT_ITEMS_SELECTOR
      )
      expect(Html2rss::MCP::Outcome.capture(result:, requested_strategy: 'auto').next_step.name).to eq(:test)
    end

    it 'emits unique heading tags for mixed heading runs instead of a parent path', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      html = <<~HTML
        <html><body>
          <div role="main">
            <h2><a href="/rel/1-0">Release 1.0 notes extra words here</a></h2>
            <p>Details about the first release that make this a real article body.</p>
            <h3><a href="/rel/1-1">Release 1.1 notes extra words here</a></h3>
            <p>Details about the second release that make this a real article body.</p>
            <h2><a href="/rel/2-0">Release 2.0 notes extra words here</a></h2>
            <p>Details about the third release that make this a real article body.</p>
          </div>
        </body></html>
      HTML
      response = html_response(html)
      articles = [
        Html2rss::Article.new(
          url: Html2rss::Url.from_absolute('https://example.com/rel/1-0'),
          title: 'Release 1.0 notes extra words here', id: '1'
        ),
        Html2rss::Article.new(
          url: Html2rss::Url.from_absolute('https://example.com/rel/1-1'),
          title: 'Release 1.1 notes extra words here', id: '2'
        ),
        Html2rss::Article.new(
          url: Html2rss::Url.from_absolute('https://example.com/rel/2-0'),
          title: 'Release 2.0 notes extra words here', id: '3'
        )
      ]
      stub_outcome(response, articles:)

      result = described_class.new(url).build
      expect(result.segment_strategy).to eq(:list)
      expect(result.config.dig(:selectors, :items, :selector)).to eq('h2, h3')
    end

    it 'emits the shared card class when mixed inner permalinks share a parent', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      html = <<~HTML
        <html><body>
          <div class="card-item">
            <a href="javascript:void(0)">Share</a>
            <h2><a href="/posts/alpha-release">Alpha release notes for the first card</a></h2>
            <p>Description text for the first clustered card goes here extra.</p>
          </div>
          <div class="card-item">
            <a href="mailto:ed@example.com">Email</a>
            <p><a href="/posts/beta-release">Beta release notes for the second card</a></p>
            <p>Description text for the second clustered card goes here extra.</p>
          </div>
          <div class="card-item">
            <a class="card" href="/posts/gamma-release">Gamma release notes for the third card</a>
            <p>Description text for the third clustered card goes here extra.</p>
          </div>
        </body></html>
      HTML
      response = html_response(html)
      articles = Html2rss::AutoSource.new(response, Html2rss::AutoSource::DEFAULT_CONFIG, vocabulary: Html2rss::Vocabulary[nil]).articles
      stub_outcome(response, articles:)

      result = described_class.new(url).build
      expect(result.segment_strategy).to eq(:list)
      expect(result.config.dig(:selectors, :items, :selector)).to eq('div.card-item')
    end

    it 'derives a cluster selector when isolated class cards cannot list-group', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      html = <<~HTML
        <html><body>
          <section>
            <nav role="navigation"><a href="/news/alpha-sidebar-notes">Alpha sidebar notes extra words here</a></nav>
            <div class="card-item">
              <a href="javascript:void(0)">Share</a>
              <h2><a href="/posts/alpha-release">Alpha release notes for the first card</a></h2>
              <p>Description text for the first clustered card goes here extra.</p>
            </div>
          </section>
          <section>
            <nav role="navigation"><a href="/news/beta-sidebar-notes">Beta sidebar notes extra words here</a></nav>
            <div class="card-item">
              <a href="mailto:ed@example.com">Email</a>
              <h2><a href="/posts/beta-release">Beta release notes for the second card</a></h2>
              <p>Description text for the second clustered card goes here extra.</p>
            </div>
          </section>
          <section>
            <nav role="navigation"><a href="/news/gamma-sidebar-notes">Gamma sidebar notes extra words here</a></nav>
            <div class="card-item">
              <a href="javascript:void(0)">Share</a>
              <h2><a href="/posts/gamma-release">Gamma release notes for the third card</a></h2>
              <p>Description text for the third clustered card goes here extra.</p>
            </div>
          </section>
        </body></html>
      HTML
      response = html_response(html)
      articles = [
        Html2rss::Article.new(
          url: Html2rss::Url.from_absolute('https://example.com/posts/alpha-release'),
          title: 'Alpha release notes for the first card', id: '1'
        ),
        Html2rss::Article.new(
          url: Html2rss::Url.from_absolute('https://example.com/posts/beta-release'),
          title: 'Beta release notes for the second card', id: '2'
        ),
        Html2rss::Article.new(
          url: Html2rss::Url.from_absolute('https://example.com/posts/gamma-release'),
          title: 'Gamma release notes for the third card', id: '3'
        )
      ]
      stub_outcome(response, articles:)

      result = described_class.new(url).build
      expect(result.segment_strategy).to eq(:cluster)
      expect(result.config.dig(:selectors, :items, :selector)).to eq('div.card-item')
    end

    it 'falls back to cluster when list yields too few matches', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      response = html_response(
        '<html><body><div class="card"><a href="/a">Alpha Beta Gamma</a></div>' \
        '<div class="card"><a href="/b">Delta Epsilon Zeta</a></div></body></html>'
      )
      articles = [
        Html2rss::Article.new(url: Html2rss::Url.from_absolute("#{url}/a"), title: 'Alpha Beta Gamma', id: '1'),
        Html2rss::Article.new(url: Html2rss::Url.from_absolute("#{url}/b"), title: 'Delta Epsilon Zeta', id: '2')
      ]
      stub_outcome(response, articles:)

      link_a = instance_double(Html2rss::Html::SST::Node,
                               attrs: instance_double(Html2rss::Html::SST::Attrs, href: '/a'))
      link_b = instance_double(Html2rss::Html::SST::Node,
                               attrs: instance_double(Html2rss::Html::SST::Attrs, href: '/b'))

      allow(Html2rss::AutoSource::Segmenter).to receive(:call) do |sst, strategy:, **|
        cluster_root = sst.index.each_node.find { _1.name.to_s == 'div' }
        next [] if strategy == :list

        [link_a, link_b].map do |link|
          instance_double(Html2rss::AutoSource::Segment, primary_link: link, root_node: cluster_root)
        end
      end
      allow(Html2rss::Url).to receive(:from_relative).and_call_original
      allow(Html2rss::Url).to receive(:from_relative).with('/a', url)
                                                     .and_return(Html2rss::Url.from_absolute("#{url}/a"))
      allow(Html2rss::Url).to receive(:from_relative).with('/b', url)
                                                     .and_return(Html2rss::Url.from_absolute("#{url}/b"))

      result = described_class.new(url).build
      expect(result.segment_strategy).to eq(:cluster)
      expect(result.has_selectors).to be true
      expect(result.config.dig(:selectors, :items, :enhance)).to be true
    end
  end

  describe 'drafting auto_source instead of selectors' do
    let(:html) { File.read(File.expand_path('../../../fixtures/capture/calendar_and_articles.html', __dir__)) }
    let(:response) { html_response(html) }
    let(:article_for) do
      lambda do |path, title|
        Html2rss::Article.new(id: path, title:, url: Html2rss::Url.from_absolute("https://example.com#{path}"))
      end
    end
    # Calendar tiles an earlier tier admitted without a title: they root the selector draft, count for nothing.
    let(:calendar_articles) do
      [article_for.call('/archive/2026', nil),
       *(1..6).map { |day| article_for.call("/archive/2026/12/#{format('%02d', day)}", nil) }]
    end
    let(:story_articles) do
      (1..4).map do |i|
        article_for.call("/news/story-#{i}-harbor-council-approves-plan",
                         "Harbor council approves plan number #{i} today")
      end
    end

    context 'when the segmenter roots the calendar tiles' do
      before do
        allow(Html2rss::AutoSource::Segmenter).to receive(:call) do |sst, strategy:, **|
          next [] unless strategy == :list

          tiles = sst.index.each_node.select { _1.name.to_s == 'div' && _1.attrs.class_names.include?('tile') }
          tiles.filter_map do |tile|
            link = sst.index.each_node.find do |node|
              node.name.to_s == 'a' && tile.equal?(sst.index.each_ancestor(node).first)
            end
            instance_double(Html2rss::AutoSource::Segment, primary_link: link, root_node: tile) if link
          end
        end
      end

      it 'drafts auto_source when it yields more usable items than the calendar selector', :aggregate_failures do
        stub_outcome(response, articles: calendar_articles + story_articles)
        result = described_class.new(url).build

        expect(result).to have_attributes(segment_strategy: :auto_source, has_selectors: false, articles_count: 11)
        expect(result.config).to include(auto_source: {})
        expect(result.config).not_to have_key(:selectors)
        expect(result.yaml).to include('auto_source: {}')
        expect { Html2rss::Config.from_hash(result.config) }.not_to raise_error
      end

      it 'keeps the selector draft when auto-source read several pages', :aggregate_failures do
        stub_outcome(response, articles: calendar_articles + story_articles, pages_read: 2)
        result = described_class.new(url).build

        expect(result.config.dig(:selectors, :items, :selector)).to eq('div.tile')
        expect(result.config).not_to have_key(:auto_source)
      end

      it 'carries the request auto_source settings into the draft', :aggregate_failures do
        stub_outcome(response, articles: calendar_articles + story_articles, pages_read: 1)
        result = described_class.new(url, limit: 7, max_pages: 2).build

        expect(result.config[:auto_source]).to eq(limit: 7, max_pages: 2)
        expect(result.yaml).to include('max_pages: 2')
      end

      it 'carries explicit request limits into the auto_source draft', :aggregate_failures do
        stub_outcome(response, articles: calendar_articles + story_articles, pages_read: 1)
        config = described_class.new(url, max_redirects: 8, max_requests: 4).build.config

        expect(config).to include(auto_source: {}, request: { max_redirects: 8, max_requests: 4 })
      end

      it 'never evaluates the selectors when auto-source has nothing usable' do
        allow(Html2rss::Selectors).to receive(:new).and_call_original
        stub_outcome(response, articles: calendar_articles)
        described_class.new(url).build

        expect(Html2rss::Selectors).not_to have_received(:new)
      end

      it 'reads page 1 only by default so the count and the fallback match the selector draft', :aggregate_failures do
        stub_outcome(response, articles: calendar_articles + story_articles, pages_read: 1)
        result = described_class.new(url).build

        expect(Html2rss::FeedPipeline).to have_received(:new)
          .with(hash_including(auto_source: hash_including(max_pages: 1)))
        expect(result).to have_attributes(segment_strategy: :auto_source, pages_read: 0)
      end

      it 'passes an explicit max_pages to the run and reports the pages read', :aggregate_failures do
        stub_outcome(response, articles: calendar_articles + story_articles, pages_read: 2)
        result = described_class.new(url, max_pages: 3).build

        expect(Html2rss::FeedPipeline).to have_received(:new)
          .with(hash_including(auto_source: hash_including(max_pages: 3)))
        expect(result.pages_read).to eq(2)
      end

      it 'counts one page of auto-source against the selector draft', :aggregate_failures do
        stub_outcome(response, articles: calendar_articles + story_articles, pages_read: 1)

        expect(described_class.new(url).build.segment_strategy).to eq(:auto_source)
      end
    end

    it 'keeps the selector draft when it out-yields auto-source', :aggregate_failures do
      stub_outcome(response, articles: story_articles.first(2))
      result = described_class.new(url).build

      expect(result.segment_strategy).to eq(:list)
      expect(result.config.dig(:selectors, :items, :selector)).to eq('article.tile')
      expect(result.config).not_to have_key(:auto_source)
    end

    it 'keeps the selector draft when both yield the same usable count', :aggregate_failures do
      stub_outcome(response, articles: story_articles)
      result = described_class.new(url).build

      expect(result.config.dig(:selectors, :items, :selector)).to eq('article.tile')
      expect(result.config).not_to have_key(:auto_source)
    end

    it 'does not count unlinked or untitled auto-source articles', :aggregate_failures do
      untitled = (1..3).map { |i| Html2rss::Article.new(id: "u#{i}", url: "https://example.com/u#{i}", description: 'text') }
      unlinked = (1..3).map { |i| Html2rss::Article.new(id: "n#{i}", title: "Unlinked story number #{i} here") }
      stub_outcome(response, articles: story_articles.first(2) + untitled + unlinked)
      result = described_class.new(url).build

      expect(result.config.dig(:selectors, :items, :selector)).to eq('article.tile')
    end

    it 'leaves a non-HTML response without selectors and without an auto_source draft', :aggregate_failures do
      stub_outcome(html_response('{}', content_type: 'application/json'), articles: story_articles)
      result = described_class.new(url).build

      expect(result).to have_attributes(has_selectors: false, segment_strategy: nil)
      expect(result.config).not_to have_key(:auto_source)
    end

    it 'judges titles in the page language', :aggregate_failures do
      allow(Html2rss::AutoSource::Cleanup).to receive(:title_reject_reason).and_call_original
      stub_outcome(html_response(html.sub('<html lang="en">', '<html lang="es">')), articles: story_articles)
      described_class.new(url).build

      expect(Html2rss::AutoSource::Cleanup).to have_received(:title_reject_reason)
        .with(anything, vocabulary: be(Html2rss::Vocabulary[:es])).at_least(:once)
    end

    it 'counts a card the page repeats once', :aggregate_failures do
      repeated = html.sub('</main>', "#{html[%r{<article.*?</article>}m]}</main>")
      off_page = article_for.call('/news/story-5-from-the-feed', 'Story five that only the feed lists')
      stub_outcome(html_response(repeated), articles: story_articles + [off_page])
      result = described_class.new(url).build

      expect(result).to have_attributes(segment_strategy: :auto_source, has_selectors: false)
    end

    it 'does not count an auto-source article with a junk title', :aggregate_failures do
      junk = article_for.call('/news/template', 'Created from Template ID 4242')
      stub_outcome(response, articles: story_articles + [junk])
      result = described_class.new(url).build

      expect(result.config.dig(:selectors, :items, :selector)).to eq('article.tile')
    end

    it 'reads the fixture through the real pipeline and segmenter', :aggregate_failures do
      # Real segmenter: it never roots the short-titled calendar tiles (it segments only the four stories), so the
      # draft is the story selector and auto-source ties it. The calendar-rooted case above stubs the segmenter.
      path = File.expand_path('../../../fixtures/capture/calendar_and_articles.html', __dir__)
      result = described_class.build(url, strategy: :local_file, local_file_path: path)

      expect(result).to have_attributes(articles_count: 4, segment_strategy: :list, has_selectors: true)
      expect(result.config.dig(:selectors, :items, :selector)).to eq('article.tile')
      expect(result.config).not_to have_key(:auto_source)
    end

    it 'keeps an items_selector hint', :aggregate_failures do
      stub_outcome(response, articles: calendar_articles + story_articles)
      result = described_class.new(url, items_selector: 'div.tile').build

      expect(result.segment_strategy).to eq(:hint)
      expect(result.config.dig(:selectors, :items, :selector)).to eq('div.tile')
    end
  end

  context 'when EntryResolution rewrites the scrape URL' do
    it 'surfaces suggested_channel_url without mutating channel.url', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      response = html_response(
        File.read('spec/fixtures/local_feed_test.html'),
        page_url: 'https://example.com/blog/list'
      )
      articles = Html2rss::AutoSource.new(response, Html2rss::AutoSource::DEFAULT_CONFIG, vocabulary: Html2rss::Vocabulary[nil]).articles
      target = Html2rss::FeedPipeline::ScrapeTarget.new(
        entry_url: url,
        effective_url: 'https://example.com/blog/list'
      )
      stub_outcome(response, articles:, scrape_target: target)

      result = described_class.new(url).build

      expect(result.config.dig(:channel, :url)).to eq(url)
      expect(result.suggested_channel_url).to eq('https://example.com/blog/list')
    end
  end
  # rubocop:enable RSpec/ExampleLength, RSpec/MultipleMemoizedHelpers, RSpec/NestedGroups
end
