# frozen_string_literal: true

# rubocop:disable RSpec/ExampleLength, RSpec/MultipleMemoizedHelpers

require 'spec_helper'

# The attempt lifecycle around the entry-resolution tournament: who spends which request slot, what the
# retry records, and when the resolved URL turns sticky. Transport is stubbed per [strategy, url].
RSpec.describe Html2rss::FeedPipeline::AutoStrategy, '#call' do
  let(:origin) { 'https://example.com' }
  let(:html_headers) { { 'content-type' => 'text/html; charset=utf-8' } }
  let(:xml_headers) { { 'content-type' => 'application/xml' } }
  let(:nav) { %w[news blog articles latest posts].map { |path| "<a href='/#{path}/'>#{path}</a>" }.join }
  let(:home_html) do
    <<~HTML
      <html><head><title>Home</title>
      <link rel="alternate" type="application/rss+xml" href="#{origin}/feed.xml">
      <link rel="https://api.w.org/" href="#{origin}/wp-json/">
      <link rel="sitemap" type="application/xml" href="#{origin}/sitemap.xml">
      </head><body><header><nav>#{nav}</nav></header><main><h1>Welcome</h1></main></body></html>
    HTML
  end
  let(:sitemap_index) do
    locations = (1..3).map { "<sitemap><loc>#{origin}/sm#{_1}.xml</loc></sitemap>" }.join
    %(<?xml version="1.0"?><sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">#{locations}</sitemapindex>)
  end
  let(:empty_urlset) do
    '<?xml version="1.0"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"></urlset>'
  end
  let(:listing_html) do
    articles = (1..8).map do |i|
      "<article><h2><a href='#{origin}/news/post-#{i}-about-something-long'>Post #{i} about something long enough" \
        "</a></h2><p>Summary text number #{i} that is reasonably long to look like an excerpt of it.</p></article>"
    end
    "<html><head><title>News</title></head><body><main>#{articles.join}</main></body></html>"
  end
  let(:listing_meta) { { 'error_category' => 'none' } }
  let(:default_pages) do
    {
      "#{origin}/" => response_for(home_html, "#{origin}/", html_headers),
      "#{origin}/sitemap.xml" => response_for(sitemap_index, "#{origin}/sitemap.xml", xml_headers),
      "#{origin}/sm1.xml" => response_for(empty_urlset, "#{origin}/sm1.xml", xml_headers),
      "#{origin}/sm2.xml" => response_for(empty_urlset, "#{origin}/sm2.xml", xml_headers),
      "#{origin}/sm3.xml" => response_for(empty_urlset, "#{origin}/sm3.xml", xml_headers),
      "#{origin}/news/" => response_for(listing_html, "#{origin}/news/", html_headers, transport_meta: listing_meta)
    }
  end
  let(:pages) { { default: default_pages, botasaurus: {} } }
  let(:requests) { [] }
  let(:raw_config) { { channel: { url: "#{origin}/" }, strategy: :auto, auto_source: {} } }
  let(:pipeline) { Html2rss::FeedPipeline.new(raw_config) }
  let(:result) { pipeline.to_result }

  def response_for(body, url, headers, transport_meta: {})
    Html2rss::RequestService::Response.new(
      body:, url: Html2rss::Url.from_absolute(url), headers:, status: 200, transport_meta:
    )
  end

  before do
    allow(Html2rss::Log).to receive(:info)
    allow(Html2rss::Log).to receive(:warn).and_return(true) # as the real logger does
    allow(Html2rss::Log).to receive(:debug)
    allow(Html2rss::RequestService).to receive(:execute) do |ctx, strategy:|
      ctx.budget.consume!
      requests << { strategy:, relation: ctx.relation, url: ctx.url.to_s }
      pages.fetch(strategy).fetch(ctx.url.to_s) { raise Html2rss::RequestService::ConnectionFailed, 'no response' }
    end
  end

  context 'when a weak home leaves only three request slots at the ceiling' do
    it 'extracts the listing instead of starving the retry', :aggregate_failures do
      expect(result.to_rss.items.size).to eq(8)
      expect(result.status).to have_attributes(
        selected_strategy: :default, scrape_url: "#{origin}/news/", entry_resolution: hash_including(applied: true)
      )
      expect(requests.size).to be <= Html2rss::RequestService::Policy::MAX_REQUESTS_CEILING
      expect(Html2rss::Log).not_to have_received(:info).with(a_string_including('auto_fallback.zero_items'))
      expect(Html2rss::Log).not_to have_received(:info).with(a_string_including('auto_fallback.selected'))
    end

    it 'fetches the winning listing once, as a probe', :aggregate_failures do
      result

      listing_requests = requests.select { _1[:url] == "#{origin}/news/" }
      expect(listing_requests).to eq([{ strategy: :default, relation: :entry_resolution, url: "#{origin}/news/" }])
    end

    it 'opens the retry session for the winning strategy and listing URL' do
      allow(pipeline).to receive(:request_session_for).and_call_original
      result

      expect(pipeline).to have_received(:request_session_for)
        .with(kind_of(Html2rss::Config), strategy: :default, resources: anything, scrape_url: "#{origin}/news/")
    end

    it 'keeps the winner transport telemetry on the recorded attempt' do
      expect(result.status.strategy_attempts.last).to include(
        strategy: :default, items_count: 8, transport_meta: listing_meta
      )
    end
  end

  context 'when the entry page yields enough items' do
    let(:head_links) { '' }
    let(:home_html) do
      articles = (1..12).map do |i|
        "<article><h2><a href='#{origin}/news/post-#{i}-about-something-long'>Post #{i} about something long " \
          "enough</a></h2><p>Summary text number #{i} that is reasonably long to look like an excerpt of it.</p>" \
          '</article>'
      end
      "<html><head><title>Home</title>#{head_links}</head><body><header><nav>#{nav}</nav></header>" \
        "<main>#{articles.join}</main></body></html>"
    end

    def feed_xml(count)
      items = (1..count).map do |i|
        "<item><title>Fresh story number #{i} from the feed</title>" \
          "<link>#{origin}/news/fresh-#{i}-from-the-feed</link>" \
          "<pubDate>Mon, 21 Dec 2026 23:#{format('%02d', 59 - i)}:00 +0000</pubDate></item>"
      end
      %(<?xml version="1.0"?><rss version="2.0"><channel><title>Feed</title><link>#{origin}/</link>) +
        "<description>d</description>#{items.join}</channel></rss>"
    end

    context 'with the site feed among the items' do
      let(:head_links) { "<link rel='alternate' type='application/rss+xml' href='#{origin}/feed.xml'>" }
      let(:default_pages) do
        super().merge("#{origin}/feed.xml" => response_for(feed_xml(12), "#{origin}/feed.xml", xml_headers))
      end

      it 'spends no request on entry resolution', :aggregate_failures do
        expect(result.to_rss.items.size).to eq(24)
        expect(requests.map { _1[:relation] }).not_to include(:entry_resolution)
        expect(result.status).to have_attributes(scrape_url: "#{origin}/", entry_resolution: nil)
      end
    end

    context 'with no feed item among them and no feed to find' do
      it 'probes the feed slot only, never a listing', :aggregate_failures do
        expect(result.to_rss.items.size).to eq(12)
        probes = requests.select { _1[:relation] == :entry_resolution }

        expect(probes.size).to eq(1)
        expect(probes.first[:url]).to eq("#{origin}/feed")
        expect(result.status).to have_attributes(entry_resolution: hash_including(applied: false))
      end
    end

    context 'with an unadvertised feed holding more recent items' do
      before do
        allow(Html2rss::AutoSource::Assessment).to receive(:surface_category_for).and_return(:high_entropy_surface)
      end

      let(:default_pages) do
        super().merge("#{origin}/feed" => response_for(feed_xml(20), "#{origin}/feed", xml_headers))
      end

      it 'switches to the feed', :aggregate_failures do
        expect(result.to_rss.items.size).to eq(20)
        expect(result.to_rss.items.first.title).to start_with('Fresh story')
        expect(result.status).to have_attributes(
          scrape_url: "#{origin}/feed", entry_resolution: hash_including(applied: true, probe_count: 1)
        )
        expect(requests.select { _1[:relation] == :entry_resolution }.size).to eq(1)
      end
    end
  end

  [5, 12].each do |count|
    context "when a plain category page holds #{count} items and the site feed holds more" do
      let(:home_html) do
        articles = (1..count).map do |i|
          "<article><h2><a href='#{origin}/news/post-#{i}-about-something-long'>Post #{i} about something long " \
            "enough</a></h2><p>Summary text number #{i} that is reasonably long to look like an excerpt.</p></article>"
        end
        "<html><head><title>Category</title></head><body><main>#{articles.join}</main></body></html>"
      end
      let(:site_feed) do
        items = (1..30).map do |i|
          "<item><title>Site story #{i}</title><link>#{origin}/other/story-#{i}</link></item>"
        end
        %(<?xml version="1.0"?><rss version="2.0"><channel><title>Site</title><link>#{origin}/</link>) +
          "<description>d</description>#{items.join}</channel></rss>"
      end
      let(:default_pages) do
        super().merge("#{origin}/feed" => response_for(site_feed, "#{origin}/feed", xml_headers))
      end

      before do
        allow(Html2rss::AutoSource::Assessment).to receive(:surface_category_for).and_return(:listing)
      end

      it 'keeps its items and makes no entry-resolution request', :aggregate_failures do
        expect(result.to_rss.items.size).to eq(count)
        expect(requests.map { _1[:relation] }).not_to include(:entry_resolution)
        expect(result.status).to have_attributes(scrape_url: "#{origin}/", entry_resolution: nil)
      end
    end
  end

  context 'when the winning listing redirects to its final URL' do
    let(:default_pages) do
      super().merge(
        "#{origin}/news/" => response_for(listing_html, "#{origin}/news-latest/", html_headers)
      )
    end

    it 'reports the final URL as the effective scrape URL', :aggregate_failures do
      expect(result.status).to have_attributes(entry_url: "#{origin}/", scrape_url: "#{origin}/news-latest/")
      expect(result.to_rss.items.size).to eq(8)
    end
  end

  context 'when the tournament must leave the next strategy its initial request' do
    let(:default_pages) { super().except("#{origin}/news/") }
    let(:pages) do
      { default: default_pages, botasaurus: { "#{origin}/" => response_for(listing_html, "#{origin}/", html_headers) } }
    end

    it 'lets the browser strategy fetch the entry page', :aggregate_failures do
      expect(result.status).to have_attributes(selected_strategy: :botasaurus)
      expect(result.to_rss.items.size).to eq(8)
      expect(requests.count { _1[:strategy] == :botasaurus }).to eq(1)
    end

    it 'logs the strategy selected after a real fallback hop' do
      result

      expect(Html2rss::Log).to have_received(:info).with(
        a_string_including('"event_name":"auto_fallback.selected"', '"strategy":"botasaurus"')
      )
    end

    it 'records the tournament even though the fallback won', :aggregate_failures do
      expect(result.status.entry_resolution).to include(applied: false)
      expect(requests.count { _1[:relation] == :entry_resolution }).to be < 5
    end
  end

  context 'when the resolved page extracts nothing' do
    let(:raw_config) do
      { channel: { url: "#{origin}/" }, strategy: :auto, request: { max_requests: 6 },
        auto_source: { scraper: { native_feed: { enabled: false }, wordpress_api: { enabled: false },
                                  sitemap: { enabled: false } } } }
    end
    let(:pages) do
      { default: default_pages,
        botasaurus: { "#{origin}/" => response_for(listing_html, "#{origin}/", html_headers) } }
    end

    before do
      allow(pipeline).to receive(:extract).and_wrap_original do |original, **kwargs|
        extraction = original.call(**kwargs)
        next extraction unless kwargs[:response].url.to_s == "#{origin}/news/"

        extraction.with(articles: [])
      end
    end

    it 'keeps the diagnostic, the entry target and moves on', :aggregate_failures do
      expect(result.status).to have_attributes(
        selected_strategy: :botasaurus, scrape_url: "#{origin}/", entry_resolution: hash_including(applied: true)
      )
      expect(result.status.strategy_attempts.map { _1[:items_count] }).to eq([0, 0, 8])
      expect(Html2rss::Log).to have_received(:info).with(
        a_string_including('"event_name":"auto_fallback.zero_items"', '"host":"example.com"', '"strategy":"default"',
                           '"next_strategy":"botasaurus"',
                           '"message":"Html2rss::FeedPipeline::AutoStrategy: auto fallback default -> botasaurus ' \
                           'after zero extracted')
      )
    end
  end

  context 'when the resolved page extraction fails' do
    let(:raw_config) do
      { channel: { url: "#{origin}/" }, strategy: :auto, request: { max_requests: 6 },
        auto_source: { scraper: { native_feed: { enabled: false }, wordpress_api: { enabled: false },
                                  sitemap: { enabled: false } } } }
    end
    let(:pages) do
      { default: default_pages,
        botasaurus: { "#{origin}/" => response_for(listing_html, "#{origin}/", html_headers) } }
    end
    let(:failure) { Html2rss::RequestService::ConnectionFailed.new('boom') }

    before do
      allow(pipeline).to receive(:extract).and_wrap_original do |original, **kwargs|
        raise failure if kwargs[:response].url.to_s == "#{origin}/news/"

        original.call(**kwargs)
      end
    end

    context 'with a request budget error' do
      let(:failure) { Html2rss::RequestService::RequestBudgetExceeded.new('spent') }

      it 'logs it, keeps the diagnostic and lets the next strategy run', :aggregate_failures do
        expect(result.status).to have_attributes(
          selected_strategy: :botasaurus, entry_resolution: hash_including(applied: true)
        )
        expect(Html2rss::Log).to have_received(:warn).with(
          a_string_including('"event_name":"entry_resolution.budget_exhausted"', '"host":"example.com"',
                             '"message":"EntryResolution: entry resolution skipped (request budget exhausted)"')
            .and(satisfy { |line| !line.include?('error_class') })
        )
        expect(Html2rss::Log).to have_received(:info).with(a_string_including('auto_fallback.zero_items'))
      end
    end

    context 'with another request error' do
      it 'logs it and lets the next strategy run', :aggregate_failures do
        expect(result.status).to have_attributes(selected_strategy: :botasaurus)
        expect(Html2rss::Log).to have_received(:info).with(a_string_including('auto_fallback.zero_items'))
        expect(Html2rss::Log).to have_received(:warn).with(
          a_string_including(
            '"event_name":"entry_resolution.retry_failed"', '"host":"example.com"',
            '"error_class":"Html2rss::RequestService::ConnectionFailed"',
            '"message":"EntryResolution: entry resolution retry failed (Html2rss::RequestService::ConnectionFailed)"'
          )
        )
      end
    end

    context 'with an error that aborts the chain' do
      let(:failure) { Html2rss::RequestService::UnsupportedUrlScheme.new('bad') }

      it 'aborts before the next strategy', :aggregate_failures do
        expect { result }.to raise_error(Html2rss::RequestService::UnsupportedUrlScheme)
        expect(requests.count { _1[:strategy] == :botasaurus }).to eq(0)
      end
    end

    context 'with a contract error' do
      let(:failure) { Html2rss::RequestService::Context::InvalidError.new('broken') }

      it 're-raises it' do
        expect { result }.to raise_error(Html2rss::RequestService::Context::InvalidError)
      end
    end
  end

  context 'when no strategy finds items' do
    let(:raw_config) do
      { channel: { url: "#{origin}/" }, strategy: :auto, request: { max_requests: 8 },
        auto_source: { scraper: { native_feed: { enabled: false }, wordpress_api: { enabled: false },
                                  sitemap: { enabled: false } } } }
    end
    let(:default_pages) { super().except("#{origin}/news/") }
    let(:pages) { { default: default_pages, botasaurus: { "#{origin}/" => default_pages.fetch("#{origin}/") } } }

    it 'runs the tournament on the first hop only', :aggregate_failures do
      allow(Html2rss::AutoSource::EntryResolution).to receive(:call).and_call_original

      expect { result }.to raise_error(Html2rss::NoItemsError)
      expect(Html2rss::AutoSource::EntryResolution).to have_received(:call).once
      expect(requests.count { _1[:strategy] == :botasaurus }).to eq(1)
    end
  end

  context 'when the resolved page is extracted through a session of its own' do
    let(:raw_config) do
      { channel: { url: "#{origin}/" }, strategy: :auto, request: { max_requests: 6 },
        auto_source: { scraper: { native_feed: { enabled: false }, wordpress_api: { enabled: false },
                                  sitemap: { enabled: false } } } }
    end
    let(:sessions) { [] }

    before do
      allow(pipeline).to receive(:request_session_for).and_wrap_original do |original, *args, **kwargs|
        original.call(*args, **kwargs).tap do |session|
          allow(session).to receive(:remember!).and_call_original
          sessions << [kwargs[:scrape_url], session]
        end
      end
    end

    it 'builds it for the resolved URL and marks the winner page as visited', :aggregate_failures do
      result

      scrape_url, session = sessions.last
      expect(sessions.size).to eq(2)
      expect(scrape_url).to eq("#{origin}/news/")
      expect(session).to have_received(:remember!).with(Html2rss::Url.from_absolute("#{origin}/news/"))
    end
  end

  context 'when the resolved page extraction spends its own follow-up requests' do
    let(:raw_config) do
      { channel: { url: "#{origin}/" }, strategy: :auto, request: { max_requests: 4 },
        auto_source: { scraper: { native_feed: { enabled: false }, wordpress_api: { enabled: false },
                                  sitemap: { enabled: false } } } }
    end
    let(:pages) do
      { default: default_pages,
        botasaurus: { "#{origin}/" => response_for(listing_html, "#{origin}/", html_headers) } }
    end

    before do
      allow(pipeline).to receive(:extract).and_wrap_original do |original, **kwargs|
        extraction = original.call(**kwargs)
        next extraction unless kwargs[:response].url.to_s == "#{origin}/news/"

        kwargs[:request_session].follow_up(url: "#{origin}/extra", relation: :auto_source, origin_url: origin)
      rescue Html2rss::RequestService::ConnectionFailed
        extraction.with(articles: [])
      end
    end

    # The retry shares the feed budget; the hold keeps the next strategy's initial request out of its reach.
    it 'leaves the next strategy its initial request', :aggregate_failures do
      expect(result.status.selected_strategy).to eq(:botasaurus)
      expect(result.status.strategy_attempts.map { |attempt| attempt[:strategy] }).to eq(%i[default botasaurus])
    end
  end

  context 'when an explicit small max_requests meets a paginated strong page on the first strategy' do
    let(:raw_config) do
      { channel: { url: "#{origin}/news/" }, strategy: :auto, request: { max_requests: 3 },
        selectors: {
          items: { selector: 'article', pagination: { strategy: 'url_template', param: 'page', max_pages: 5 } },
          title: { selector: 'h2' }, url: { selector: 'a', extractor: 'href' }
        } }
    end
    let(:page_two) { listing_html.gsub('post-', 'more-') }
    let(:pages) do
      { default: { "#{origin}/news/" => response_for(listing_html, "#{origin}/news/", html_headers),
                   "#{origin}/news/?page=2" => response_for(page_two, "#{origin}/news/?page=2", html_headers) },
        botasaurus: {} }
    end

    # Pinned trade-off: the held slot comes out of the first strategy's follow-ups, even when it succeeds.
    it 'gives the first strategy its entry and one follow-up, then stops pagination', :aggregate_failures do
      expect(result.status.selected_strategy).to eq(:default)
      expect(requests.map { |request| request[:url] }).to eq(["#{origin}/news/", "#{origin}/news/?page=2"])
      expect(Html2rss::Log).to have_received(:warn).with(/pagination stopped at .*page=3 - Request budget exhausted/)
    end
  end

  context 'when max_pages asks for the next page of the resolved listing' do
    let(:raw_config) do
      { channel: { url: "#{origin}/" }, strategy: :auto,
        auto_source: { max_pages: 2, scraper: { native_feed: { enabled: false }, wordpress_api: { enabled: false },
                                                sitemap: { enabled: false } } } }
    end
    let(:next_listing_html) do
      listing_html.gsub('Post ', 'Later post ').gsub('post-', 'later-post-').sub(/<link[^>]*>/, '')
    end
    let(:paged_listing_html) { listing_html.sub('</head>', %(<link rel="next" href="/news/?page=2"></head>)) }
    let(:pages) do
      { default: default_pages.merge(
        "#{origin}/news/" => response_for(paged_listing_html, "#{origin}/news/", html_headers,
                                          transport_meta: listing_meta),
        "#{origin}/news/?page=2" => response_for(next_listing_html, "#{origin}/news/?page=2", html_headers)
      ), botasaurus: {} }
    end

    it 'extracts an item that only the second page carries', :aggregate_failures do
      titles = result.to_rss.items.map { |item| item.title.to_s }

      expect(result.status.scrape_url).to eq("#{origin}/news/")
      expect(titles).to include(a_string_starting_with('Post 1 '), a_string_starting_with('Later post 1 '))
    end
  end
end

# rubocop:enable RSpec/ExampleLength, RSpec/MultipleMemoizedHelpers
