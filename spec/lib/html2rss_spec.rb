# frozen_string_literal: true

require 'nokogiri'

RSpec.describe Html2rss do
  let(:config_file) { File.join(%w[spec fixtures feeds.test.yml]) }
  let(:name) { 'releases_page' }

  it 'has a version number' do
    expect(Html2rss::VERSION).not_to be_nil
  end

  it 'config_from_yaml_file loads a single-feed file without a feed name' do
    expect(described_class.config_from_yaml_file('spec/fixtures/single.test.yml')).to be_a(Hash)
  end

  describe '.config_from_yaml_file(file, feed_name = nil)' do
    subject(:feed) do
      described_class.config_from_yaml_file(config_file, name)
    end

    context 'with known name' do
      it { expect(feed).to be_a(Hash) }
    end

    context 'with unknown name' do
      it 'raises InvalidConfig' do
        expect { described_class.config_from_yaml_file(config_file, 'unknown') }
          .to raise_error(Html2rss::Config::InvalidConfig)
      end
    end
  end

  describe '.feed_result' do
    let(:config) do
      {
        channel: { url: 'https://example.com/news', title: 'Example News' },
        strategy: :default,
        selectors: {
          items: { selector: 'article' },
          title: { selector: 'h1' }
        }
      }
    end
    let(:response) do
      Html2rss::RequestService::Response.new(
        body: '<html><body><article><a href="/n/item"><h1>item</h1></a></article></body></html>',
        url: Html2rss::Url.from_absolute('https://example.com/news'),
        headers: { 'content-type' => 'text/html' },
        status: 200
      )
    end

    before do
      allow(Html2rss::RequestService).to receive(:execute) do |ctx, strategy:|
        ctx.budget.consume!
        raise "Unexpected strategy #{strategy}" unless strategy == :default

        response
      end
    end

    it 'returns an opaque FeedResult that renders RSS and JSON Feed', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      result = described_class.feed_result(config)

      expect(result).to be_a(Html2rss::FeedResult)
      expect(result).not_to be_empty
      expect(result.status).to be_a(Html2rss::Status)
      expect(described_class.feed(config)).to be_a(RSS::Rss)
      expect(described_class.feed_result(config).to_json_feed).to include(:version, :items)
    end

    it 'accepts the config as keywords' do
      expect(described_class.feed_result(**config)).not_to be_empty
    end

    it 'accepts request_id beside a Hash config' do
      expect(described_class.feed_result(config, request_id: 'web-1a2b')).not_to be_empty
    end

    it 'accepts a brace-less literal config', :aggregate_failures do
      result = described_class.feed_result(channel: { url: 'https://example.com/news' }, strategy: :default,
                                           selectors: { items: { selector: 'article' }, title: { selector: 'h1' } })

      expect(result).not_to be_empty
      expect(Html2rss::RequestService).to have_received(:execute)
        .with(having_attributes(request_id: nil), strategy: :default)
    end

    it 'passes request_id to the request context' do
      described_class.feed_result(config, request_id: 'web-1a2b')

      expect(Html2rss::RequestService).to have_received(:execute)
        .with(having_attributes(request_id: 'web-1a2b'), strategy: :default)
    end

    [[nil, {}], [{ channel: {} }, { strategy: :default }]].each do |raw_config, keywords|
      it "rejects #{raw_config ? 'both a Hash and keyword' : 'no'} config" do
        expect { described_class.feed_result(raw_config, **keywords) }
          .to raise_error(Html2rss::InvalidOption, 'pass the feed config either as a Hash or as keywords')
      end
    end

    context 'when the enclosure selector picks an image and no image selector is configured' do
      let(:config) do
        { channel: { url: 'https://example.com/news', title: 'Example News' }, strategy: :default,
          selectors: { items: { selector: 'article', enhance: false }, title: { selector: 'h1' },
                       url: { selector: 'a', extractor: 'href' },
                       enclosure: { selector: 'img', extractor: 'attribute', attribute: 'src' } } }
      end
      let(:response) do
        Html2rss::RequestService::Response.new(
          body: '<article><h1>Harbor reopens</h1><a href="/a">Read</a><img src="/i/harbor.jpg"></article>',
          url: Html2rss::Url.from_absolute('https://example.com/news'),
          headers: { 'content-type' => 'text/html' }, status: 200
        )
      end

      it 'makes that image the item image in RSS and JSON Feed, never the RSS enclosure', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        item = Nokogiri.XML(described_class.feed(config).to_s).at_css('channel > item')
        json_item = described_class.feed_result(config).to_json_feed[:items].first

        expect(item.css('enclosure')).to be_empty
        expect(Nokogiri::HTML5.fragment(item.at_css('description').text).at_css('img')['src'])
          .to eq('https://example.com/i/harbor.jpg')
        expect(json_item[:image]).to eq('https://example.com/i/harbor.jpg')
      end
    end
  end

  describe '.feed' do
    context 'with config being a Hash' do
      subject(:xml) { Nokogiri.XML(feed_return.to_s) }

      let(:config) do
        described_class.config_from_yaml_file(config_file, name)
      end
      let(:feed_return) { VCR.use_cassette(name) { described_class.feed(config) } }

      before do
        allow(Html2rss::RequestService).to receive(:execute).and_call_original
      end

      it 'returns a RSS::Rss instance & sets the request headers', :aggregate_failures do
        expect(feed_return).to be_a(RSS::Rss)
        expect(Html2rss::RequestService).to have_received(:execute) do |ctx, strategy:|
          expect(strategy).to eq(:default)
          expect(ctx.headers).to include(config[:headers].transform_keys(&:to_s))
        end
      end

      # Item XML shape (pubDate, category, enclosure attrs, description rel/target) is owned by
      # feed_builder/rss_spec + sanitize_html_spec. Keep one VCR smoke here.
      # The configured enclosure is an avatar image URL without type or file extension: no downloadable
      # document (Article::Enclosure#document?), so it is no RSS enclosure.
      it 'builds channel metadata and a guid smoke item without an untyped RSS enclosure', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        expect(xml.css('channel > title').text).to eq 'Releases · example/widget'
        expect(xml.css('channel > link').text).to eq 'https://example.com/example/widget/releases'
        expect(xml.css('channel > item').count).to be > 0

        item = xml.css('channel > item').first
        expect(item.css('guid').text).to eq '1wfs54k'
        expect(item.css('enclosure')).to be_empty
      end

      context 'with items having order key and reverse as value' do
        before do
          config[:selectors][:items][:order] = 'reverse'
        end

        it 'reverses the item ordering' do
          expect(xml.css('channel > item').last.css('title').text).to eq 'v3.2.1 (ana)'
        end
      end
    end

    context 'with config having channel headers and header accepts json' do
      let(:feed) do
        VCR.use_cassette('echo_headers') do
          described_class.feed(feed_config)
        end
      end

      let(:feed_config) do
        {
          headers: {
            Accept: 'application/json',
            'User-Agent': 'html2rss-request',
            'X-Something': 'Foobar',
            Authorization: 'Token deadbea7',
            Cookie: 'monster=MeWantCookie'
          },
          channel: {
            url: 'https://example.com/headers',
            title: 'Echoed request headers'
          },
          selectors: {
            items: { selector: 'object > headers' },
            title: { selector: 'host' },
            url: { extractor: 'static', static: 'https://example.com/headers' },
            something: { selector: 'x-something' },
            authorization: { selector: 'authorization' },
            cookie: { selector: 'cookie' },
            categories: %i[title something authorization cookie]
          }
        }
      end

      it 'converts response to xml which has the information', :aggregate_failures do
        expect(feed.items.size).to eq 1
        expect(feed.items.first.categories.map(&:content)).to include('example.com', 'Foobar', 'Token deadbea7',
                                                                      'monster=MeWantCookie')
      end
    end

    context 'with config having selectors and is json response' do
      subject(:feed) do
        VCR.use_cassette(name) do
          config = described_class.config_from_yaml_file(config_file, name)
          described_class.feed(config)
        end
      end

      let(:name) { 'json' }

      context 'with returned config' do
        subject(:xml) { Nokogiri.XML(feed.to_s) }

        it 'has the description derived from markdown' do
          expect(
            xml.css('item > description').first.text
          ).to eq "<h1>THE LIGHTHOUSE KEEPER</h1>\n\n<p>MPAA rating: R</p>"
        end
      end
    end

    context 'with selectors.items pagination enabled' do
      subject(:feed) { described_class.feed(config) }

      let(:config) do
        {
          strategy: :default,
          channel: { url: 'https://example.com/news', title: 'Example News' },
          selectors: {
            items: { selector: 'article', pagination: { max_pages: 3 } },
            title: { selector: 'h1' }
          }
        }
      end

      before do
        allow(Html2rss::RequestService).to receive(:execute).and_wrap_original do |_original, ctx, **_kwargs|
          ctx.budget.consume!

          case ctx.url.to_s
          when 'https://example.com/news'
            Html2rss::RequestService::Response.new(
              body: <<~HTML,
                <html><head><link rel="next" href="/news?page=2"></head><body><article><a href="/n/page1"><h1>page1</h1></a></article></body></html>
              HTML
              url: ctx.url,
              headers: { 'content-type' => 'text/html' }
            )
          when 'https://example.com/news?page=2'
            Html2rss::RequestService::Response.new(
              body: '<html><body><article><a href="/n/page2"><h1>page2</h1></a></article></body></html>',
              url: ctx.url,
              headers: { 'content-type' => 'text/html' }
            )
          else
            raise "Unexpected URL #{ctx.url}"
          end
        end
      end

      it 'collects items from pagination follow-up pages', :aggregate_failures do
        expect(feed.items.map(&:title)).to eq(%w[page1 page2])
        expect(Html2rss::RequestService).to have_received(:execute).twice
      end

      context 'when max_redirects is configured' do
        let(:config) do
          {
            strategy: :default,
            request: { max_redirects: 8 },
            channel: { url: 'https://example.com/news', title: 'Example News' },
            selectors: {
              items: { selector: 'article' },
              title: { selector: 'h1' }
            }
          }
        end

        it 'builds the request policy with the configured redirect limit', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
          feed

          expect(Html2rss::RequestService).to have_received(:execute).with(
            satisfy do |ctx|
              ctx.policy.max_redirects == 8 &&
                ctx.url.to_s == 'https://example.com/news'
            end,
            strategy: :default
          )
        end
      end

      context 'when max_requests is configured' do
        let(:config) do
          {
            strategy: :default,
            request: { max_requests: 8 },
            channel: { url: 'https://example.com/news', title: 'Example News' },
            selectors: {
              items: { selector: 'article' },
              title: { selector: 'h1' }
            }
          }
        end

        it 'builds the request policy with the configured request budget', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
          feed

          expect(Html2rss::RequestService).to have_received(:execute).with(
            satisfy do |ctx|
              ctx.policy.max_requests == 8 &&
                ctx.url.to_s == 'https://example.com/news'
            end,
            strategy: :default
          )
        end
      end

      # Redirected-host rel-next origin: pager unit + request_session follow-up smoke.

      context 'when max_pages exceeds the system pagination ceiling' do
        let(:config) do
          {
            strategy: :default,
            channel: { url: 'https://example.com/news', title: 'Example News' },
            selectors: {
              items: { selector: 'article', pagination: { max_pages: 20 } },
              title: { selector: 'h1' }
            }
          }
        end

        before do
          allow(Html2rss::RequestService).to receive(:execute).and_wrap_original do |_original, ctx, **_kwargs|
            ctx.budget.consume!

            page_number = ctx.url.query.to_s[/((?:^|&)page=)(\d+)/, 2] || '1'
            next_page = page_number.to_i + 1
            next_link = next_page <= 20 ? %(<link rel="next" href="/news?page=#{next_page}">) : ''

            Html2rss::RequestService::Response.new(
              body: "<html><head>#{next_link}</head><body><article><a href=\"/p#{page_number}\">" \
                    "<h1>page#{page_number}</h1></a></article></body></html>",
              url: ctx.url,
              headers: { 'content-type' => 'text/html' }
            )
          end
        end

        it 'caps total pages at the system budget ceiling and logs the clamp', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
          allow(Html2rss::Log).to receive(:warn)

          expect(feed.items.map(&:title)).to eq(
            %w[page1 page2 page3 page4 page5 page6 page7 page8 page9 page10]
          )
          expect(Html2rss::RequestService).to have_received(:execute).exactly(
            Html2rss::RequestService::Policy::MAX_REQUESTS_CEILING
          ).times
          expect(Html2rss::Log).to have_received(:warn).with(
            /Html2rss::RequestSession: pagination max_pages=20 exceeds system ceiling=10; clamping to 10/
          )
        end
      end
    end

    context 'with config without title selector' do
      subject(:feed) do
        VCR.use_cassette(name) do
          config = described_class.config_from_yaml_file(config_file, name)
          described_class.feed(config)
        end
      end

      let(:name) { 'notitle' }

      it 'returns a RSS:Rss instance' do
        expect(feed).to be_a(RSS::Rss)
      end

      context 'with item' do
        let(:guid) { feed.items.first.guid.content }

        it 'autogenerates a guid', :aggregate_failures do
          expect(guid).to be_a(String)
          expect(guid).not_to be_empty
        end
      end
    end

    # Auto-fallback chain authority lives in feed_pipeline_spec.
    # Keep one public-API smoke: omitted strategy still surfaces fallback items.
    context 'when strategy is omitted' do
      subject(:feed) { described_class.feed(config) }

      let(:config) do
        {
          channel: { url: 'https://example.com/news', title: 'Example News' },
          selectors: {
            items: { selector: 'article' },
            title: { selector: 'h1' }
          }
        }
      end

      before do
        allow(Html2rss::RequestService).to receive(:execute) do |ctx, strategy:|
          ctx.budget.consume!
          body = if strategy == :default
                   '<html><body><div>empty</div></body></html>'
                 else
                   '<html><body><article><a href="/n/bota"><h1>bota</h1></a></article></body></html>'
                 end
          Html2rss::RequestService::Response.new(
            body:,
            url: Html2rss::Url.from_absolute('https://example.com/news'),
            headers: { 'content-type' => 'text/html' }
          )
        end
      end

      it 'returns items from the auto fallback chain' do
        expect(feed.items.map(&:title)).to eq(['bota'])
      end
    end

    context 'with non-auto strategy and zero items' do
      subject(:feed) { described_class.feed(config) }

      let(:config) do
        {
          strategy: :default,
          channel: { url: 'https://example.com/news', title: 'Example News' },
          selectors: {
            items: { selector: 'article' },
            title: { selector: 'h1' }
          }
        }
      end

      before do
        allow(Html2rss::RequestService).to receive(:execute).and_wrap_original do |_original, ctx, **_kwargs|
          ctx.budget.consume!
          Html2rss::RequestService::Response.new(
            body: '<html><body><div>empty</div></body></html>',
            url: ctx.url,
            headers: { 'content-type' => 'text/html' }
          )
        end
      end

      it 'returns an empty feed without auto fallback errors' do
        expect(feed.items).to be_empty
      end
    end
  end

  describe '.feed_result JSON Feed rendering' do
    context 'with config being a Hash' do
      let(:config) do
        described_class.config_from_yaml_file(config_file, name)
      end
      let(:feed_return) { VCR.use_cassette(name) { described_class.feed_result(config).to_json_feed } }
      let(:first_item) { feed_return[:items].first }

      it 'returns the channel metadata' do
        expect(feed_return).to include(
          version: 'https://jsonfeed.org/version/1.1',
          title: 'Releases · example/widget',
          home_page_url: 'https://example.com/example/widget/releases'
        )
      end

      it 'returns items' do
        expect(feed_return[:items]).not_to be_empty
      end

      it 'serializes the first item' do
        expect(first_item).to include(
          title: 'v3.2.1 (ana)',
          url: 'https://example.com/example/widget/releases/tag/v3.2.1'
        )
      end
    end
  end

  describe '.scrape' do
    let(:news_site_result) do
      VCR.use_cassette('news_site') { described_class.scrape('https://www.example.com/', limit: 10_000) }
    end

    it 'passes url, strategy, and limit into the config', :aggregate_failures do
      allow(described_class).to receive(:feed_result) { |config| config }

      config = described_class.scrape('https://example.com/page', strategy: :default, limit: 3)
      expect(config.dig(:channel, :url)).to eq('https://example.com/page')
      expect(config[:strategy]).to eq(:default)
      expect(config.dig(:auto_source, :limit)).to eq(3)
    end

    it 'sets local_file_path without dropping request limits', :aggregate_failures do
      allow(described_class).to receive(:feed_result) { |config| config }

      config = described_class.scrape('https://example.com', local_file_path: '/tmp/p.html', max_redirects: 2)
      expect(config.dig(:request, :local_file_path)).to eq('/tmp/p.html')
      expect(config.dig(:request, :max_redirects)).to eq(2)
    end

    it 'passes an items selector' do
      allow(described_class).to receive(:feed_result) { |config| config }

      config = described_class.scrape('https://example.com', items_selector: '.card')
      expect(config.dig(:selectors, :items)).to eq(selector: '.card', enhance: true)
    end

    it 'omits local_file_path and the request budget when none is given', :aggregate_failures do
      allow(described_class).to receive(:feed_result) { |config| config }

      config = described_class.scrape('https://example.com')
      expect(config[:request]).to be_nil
      expect(config).not_to have_key(:strategy)
    end

    it 'derives the request budget by default and honors an explicit one', :aggregate_failures do
      allow(described_class).to receive(:feed_result) { |config| config }
      budget = ->(config) { Html2rss::FeedPipeline::RuntimePolicy.from_config(Html2rss::Config.from_hash(config)).max_requests }

      expect(budget.call(described_class.scrape('https://example.com'))).to eq(10)
      expect(budget.call(described_class.scrape('https://example.com', max_requests: 4))).to eq(4)
    end

    it 'writes max_pages into the auto-source config' do
      allow(described_class).to receive(:feed_result) { |config| config }

      expect(described_class.scrape('https://example.com', max_pages: 3).dig(:auto_source, :max_pages)).to eq(3)
    end

    it 'reserves the follow-up request slots of max_pages' do
      allow(described_class).to receive(:feed_result) { |config| config }
      slots = [{ max_pages: 1 }, { max_pages: 3 }].map { |options| baseline_request_slots(described_class.scrape('https://example.com', **options)) }

      expect(slots.last - slots.first).to eq(Html2rss::RequestSession::Pager.request_slots_for(3))
    end

    it 'leaves max_pages out by default' do
      allow(described_class).to receive(:feed_result) { |config| config }

      expect(described_class.scrape('https://example.com').fetch(:auto_source)).not_to have_key(:max_pages)
    end

    context 'when the listing links rel=next' do
      let(:pages) do
        { '/news' => [%w[Alpha Bravo Charlie], '/news?page=2'],
          '/news?page=2' => [%w[Delta Echo Foxtrot], '/news?page=3'],
          '/news?page=3' => [%w[Golf Hotel India], nil] }
      end
      let(:titles) do
        lambda do |**options|
          result = described_class.scrape('https://example.com/news', strategy: :default, **options)
          result.to_json_feed[:items].map { |item| item[:title] }
        end
      end

      before do
        allow(Html2rss::RequestService).to receive(:execute).and_wrap_original do |_original, ctx, **_kwargs|
          ctx.budget.consume!
          names, next_path = pages.fetch(ctx.url.path + (ctx.url.query ? "?#{ctx.url.query}" : ''))
          link = next_path ? %(<link rel="next" href="#{next_path}">) : ''
          cards = names.map do |name|
            "<article><h2><a href=\"/#{name.downcase}\">#{name} story headline</a></h2>" \
              '<p>Summary text of the story that is long enough to count as a description.</p></article>'
          end
          Html2rss::RequestService::Response.new(
            body: "<html><head>#{link}</head><body><main>#{cards.join}</main></body></html>",
            url: ctx.url, headers: { 'content-type' => 'text/html' }
          )
        end
      end

      it 'reads page 2 by default, and only max_pages: 1 turns it off', :aggregate_failures do
        expect(titles.call).to include('Alpha story headline', 'Delta story headline')
        expect(titles.call).not_to include('Golf story headline')
        expect(titles.call(max_pages: 1)).to include('Alpha story headline')
        expect(titles.call(max_pages: 1)).not_to include('Delta story headline')
        expect(titles.call(max_pages: 3)).to include('Golf story headline')
      end
    end

    it 'returns the feed result from the pipeline' do
      feed_result = instance_double(Html2rss::FeedResult)
      allow(described_class).to receive(:feed_result).and_return(feed_result)

      expect(described_class.scrape('https://example.com')).to eq(feed_result)
    end

    it 'forwards the default auto strategy' do
      allow(described_class).to receive(:feed_result) { |config| config }
      allow(Html2rss::Config::RequestControls).to receive(:from_shortcut).and_call_original
      described_class.scrape('https://example.com')
      expect(Html2rss::Config::RequestControls).to have_received(:from_shortcut).with(hash_including(strategy: :auto))
    end

    it 'forwards max_requests into the request controls' do
      allow(described_class).to receive(:feed_result) { |config| config }

      expect(described_class.scrape('https://example.com', max_requests: 8).dig(:request, :max_requests)).to eq(8)
    end

    it 'forwards keep_different_domain' do
      allow(described_class).to receive(:feed_result) { |config| config }

      config = described_class.scrape('https://example.com', keep_different_domain: true)
      expect(config.dig(:auto_source, :cleanup, :keep_different_domain)).to be true
    end

    it 'forwards keep_sponsored' do
      allow(described_class).to receive(:feed_result) { |config| config }

      config = described_class.scrape('https://example.com', keep_sponsored: true)
      expect(config.dig(:auto_source, :cleanup, :keep_sponsored)).to be true
    end

    context 'with the news_site cassette' do
      let(:rss) { news_site_result.to_rss }
      let(:json_feed) { news_site_result.to_json_feed }

      before { stub_request(:get, %r{\Ahttps://www\.example\.com/.+}).to_return(status: 404) }

      it 'renders RSS with channel and items', :aggregate_failures, :slow do
        expect(rss).to be_a(RSS::Rss)
        expect(rss.channel.title).to eq 'Example Daily - Latest news, background and video'
        expect(rss.channel.link).to eq 'https://www.example.com/'
        # eTLD+1 keeps same-site portal hosts (live.example.com, go.example.com) with www.example.com.
        expect(rss.items.size).to eq(20)
      end

      it 'renders JSON Feed with channel metadata and items', :aggregate_failures, :slow do # rubocop:disable RSpec/ExampleLength
        expect(json_feed).to include(
          version: 'https://jsonfeed.org/version/1.1',
          title: 'Example Daily - Latest news, background and video',
          home_page_url: 'https://www.example.com/'
        )
        expect(json_feed[:items].size).to eq(20)
      end

      it 'emits item titles without a clock-time or screen-reader label prefix', :aggregate_failures, :slow do
        titles = json_feed[:items].map { _1[:title].to_s }

        expect(titles.grep(/\A[^:]{0,40}\d{1,2}:\d{2}/)).to be_empty
        expect(titles.grep(/\A\p{L}+:\s+\p{L}+:\s/)).to be_empty
      end
    end
  end

  describe '.inspect' do
    it 'delegates to Inspect.call' do # rubocop:disable RSpec/ExampleLength
      allow(Html2rss::Curation::Inspect).to receive(:call).with(
        url: 'https://example.com', strategy: :auto, deep: false
      )
      described_class.inspect('https://example.com')
      expect(Html2rss::Curation::Inspect).to have_received(:call).with(
        url: 'https://example.com', strategy: :auto, deep: false
      )
    end

    it 'forwards unknown options to diagnostics' do
      expect { described_class.inspect('https://example.com', not_an_option: true) }.to raise_error(ArgumentError)
    end
  end

  describe '.recon' do
    it 'delegates to Recon.call' do
      allow(Html2rss::Curation::Recon).to receive(:call).with('https://example.com', strategy: :auto)
      described_class.recon('https://example.com')
      expect(Html2rss::Curation::Recon).to have_received(:call).with('https://example.com', strategy: :auto)
    end

    it 'forwards extra recon options' do
      allow(Html2rss::Curation::Recon).to receive(:call)
      described_class.recon('https://example.com', cache_dir: '/tmp/c')
      expect(Html2rss::Curation::Recon).to have_received(:call).with('https://example.com', strategy: :auto,
                                                                                            cache_dir: '/tmp/c')
    end
  end

  describe '.test' do
    it 'delegates to Test.call' do # rubocop:disable RSpec/ExampleLength
      allow(Html2rss::Curation::Test).to receive(:call).with(
        'config.yml', nil, min_items: 1, params: {}, strategy: nil, strict_quality: false, compare_enhance: false,
                           sample_limit: 3, probe_native_feed: true, request_id: nil
      )
      described_class.test('config.yml')
      expect(Html2rss::Curation::Test).to have_received(:call).with(
        'config.yml', nil, min_items: 1, params: {}, strategy: nil, strict_quality: false, compare_enhance: false,
                           sample_limit: 3, probe_native_feed: true, request_id: nil
      )
    end

    it 'forwards the feed name and strategy' do # rubocop:disable RSpec/ExampleLength
      allow(Html2rss::Curation::Test).to receive(:call)
      described_class.test('config.yml', 'named', strategy: :default)
      expect(Html2rss::Curation::Test).to have_received(:call).with(
        'config.yml', 'named',
        min_items: 1, params: {}, strategy: :default, strict_quality: false, compare_enhance: false, sample_limit: 3,
        probe_native_feed: true, request_id: nil
      )
    end

    it 'forwards the caller request ID' do
      allow(Html2rss::Curation::Test).to receive(:call)
      described_class.test('config.yml', request_id: 'web-1a2b')

      expect(Html2rss::Curation::Test).to have_received(:call).with('config.yml', nil,
                                                                    hash_including(request_id: 'web-1a2b'))
    end
  end

  describe '.apply' do
    it 'delegates to Apply.call', :aggregate_failures do
      config = { channel: { url: 'https://example.com' } }
      result = instance_double(Html2rss::Curation::Apply::Result)
      allow(Html2rss::Curation::Apply).to receive(:call).and_return(result)

      expect(described_class.apply(config, save: true, id: 'a', force: true)).to eq(result)
      expect(Html2rss::Curation::Apply).to have_received(:call).with(config, save: true, id: 'a', force: true)
    end
  end

  describe '.batch_scrape' do
    it 'delegates to Batch.batch_scrape', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      batch_result = instance_double(Html2rss::Curation::Batch::BatchResult)
      allow(Html2rss::Curation::Batch).to receive(:batch_scrape).and_return(batch_result)

      expect(described_class.batch_scrape(%w[https://a.test https://b.test], limit: 5)).to eq(batch_result)
      expect(Html2rss::Curation::Batch).to have_received(:batch_scrape).with(
        urls: %w[https://a.test https://b.test],
        strategy: :auto,
        limit: 5,
        concurrency: Html2rss::Curation::Batch::DEFAULT_CONCURRENCY
      )
    end

    it 'defaults limit to 10' do # rubocop:disable RSpec/ExampleLength
      batch_result = instance_double(Html2rss::Curation::Batch::BatchResult)
      allow(Html2rss::Curation::Batch).to receive(:batch_scrape).and_return(batch_result)
      described_class.batch_scrape(%w[https://a.test])
      expect(Html2rss::Curation::Batch).to have_received(:batch_scrape).with(
        urls: %w[https://a.test], strategy: :auto, limit: 10, concurrency: Html2rss::Curation::Batch::DEFAULT_CONCURRENCY
      )
    end
  end

  describe '.batch_inspect' do
    it 'delegates to Batch.batch_inspect', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      batch_result = instance_double(Html2rss::Curation::Batch::BatchResult)
      allow(Html2rss::Curation::Batch).to receive(:batch_inspect).and_return(batch_result)

      expect(described_class.batch_inspect(%w[https://a.test])).to eq(batch_result)
      expect(Html2rss::Curation::Batch).to have_received(:batch_inspect).with(
        urls: %w[https://a.test],
        strategy: :auto,
        concurrency: Html2rss::Curation::Batch::DEFAULT_CONCURRENCY
      )
    end
  end

  describe '.batch_recon' do
    it 'delegates to Batch.batch_recon', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      batch_result = instance_double(Html2rss::Curation::Batch::BatchResult)
      allow(Html2rss::Curation::Batch).to receive(:batch_recon).and_return(batch_result)

      expect(described_class.batch_recon(%w[https://a.test], cache_dir: '/tmp/cache')).to eq(batch_result)
      expect(Html2rss::Curation::Batch).to have_received(:batch_recon).with(
        urls: %w[https://a.test],
        strategy: :auto,
        concurrency: Html2rss::Curation::Batch::DEFAULT_CONCURRENCY,
        cache_dir: '/tmp/cache'
      )
    end
  end

  describe '.capture' do
    it 'returns Capture::CaptureResult from Capture.build', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      capture_result = instance_double(Html2rss::Curation::Capture::CaptureResult)
      allow(Html2rss::Curation::Capture).to receive(:build).and_return(capture_result)

      expect(described_class.capture('https://example.com', topics: ['tech'], title: 'Example')).to eq(capture_result)
      expect(Html2rss::Curation::Capture).to have_received(:build).with(
        'https://example.com',
        hash_including(strategy: :auto, topics: ['tech'], title: 'Example')
      )
    end
  end

  describe '.validate' do
    it 'validates hash config' do
      config = { channel: { url: 'https://example.com' }, selectors: { items: { selector: 'div' } } }
      expect(described_class.validate(config)).to be_success
    end

    it 'forwards a feed name from a multi-feed file' do
      expect(described_class.validate('spec/fixtures/feeds.test.yml', 'releases_page')).to be_success
    end

    it 'forwards dynamic params' do
      config = { channel: { url: 'https://example.com/%<section>s' }, selectors: { items: { selector: 'div' } } }
      expect(described_class.validate(config, params: { section: 'news' })).to be_success
    end

    it 'validates yaml file' do
      expect(described_class.validate('spec/fixtures/single.test.yml')).to be_a(Html2rss::Config::ValidationReport)
    end

    it 'validates yaml string' do
      yaml = "channel:\n  url: https://example.com\nselectors:\n  items:\n    selector: div\n"
      expect(described_class.validate(yaml)).to be_a(Html2rss::Config::ValidationReport)
    end

    it 'returns ValidationReport for unparseable YAML', :aggregate_failures do
      result = described_class.validate("- items\n")
      expect(result).to be_a(Html2rss::Config::ValidationReport)
      expect(result).not_to be_success
      expect(result.issues.map(&:code)).to include(:parse)
    end
  end

  describe '.schema_json' do
    it 'returns schema JSON string', :aggregate_failures do
      expect(described_class.schema_json).to be_a(String)
      expect(described_class.schema_json).to include('$schema')
    end

    it 'pretty-prints unless pretty is false', :aggregate_failures do
      expect(described_class.schema_json).to include("\n")
      expect(described_class.schema_json(pretty: false)).not_to include("\n")
    end
  end

  describe '.logger=' do
    after { described_class.reset_defaults! }

    it 'rejects a non-Logger' do
      expect { described_class.logger = Object.new }.to raise_error(Html2rss::InvalidOption, /logger must be a Logger/)
    end

    it 'stores the given logger' do
      logger = Logger.new(nil)
      described_class.logger = logger
      expect(described_class.logger).to equal(logger)
    end
  end
end
