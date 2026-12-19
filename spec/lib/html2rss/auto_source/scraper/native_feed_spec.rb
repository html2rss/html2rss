# frozen_string_literal: true

# rubocop:disable RSpec/ExampleLength

require 'spec_helper'

RSpec.describe Html2rss::AutoSource::Scraper::NativeFeed do
  let(:page_url) { Html2rss::Url.from_absolute('https://example.com/blog/') }
  let(:parsed_body) do
    Nokogiri::HTML5(<<~HTML)
      <html><head>
        <link rel="alternate" type="application/rss+xml" href="/feed.xml" title="Blog">
      </head>
      <body>
        <article><h1><a href="/posts/1">Structured title</a></h1></article>
      </body></html>
    HTML
  end

  describe '.options_key' do
    it { expect(described_class.options_key).to eq(:native_feed) }
  end

  describe '#stated_dates?' do
    it 'is true: feed items state their dates' do
      expect(described_class.new(parsed_body, url: page_url).stated_dates?).to be(true)
    end
  end

  describe '.request_slots' do
    it 'reserves one follow-up slot for discovery/fetch' do
      expect(described_class.request_slots({})).to eq(1)
    end
  end

  describe '.articles?' do
    it 'claims pages that advertise a syndication alternate' do
      expect(described_class.articles?(parsed_body)).to be true
    end

    it 'claims href-shaped alternates whose type is not a feed MIME type' do
      doc = Nokogiri::HTML5(<<~HTML)
        <html><head>
          <link rel="alternate" type="text/xml" href="/blog/feed.xml">
        </head></html>
      HTML

      expect(described_class.articles?(doc)).to be true
    end

    {
      'a body link' => '<body><link rel="alternate" type="application/rss+xml" href="/x"></body>',
      'an uppercase REL' => '<head><link REL="ALTERNATE" type="application/rss+xml" href="/x"></head>',
      'a JSON alternate whose href lacks feed' =>
        '<head><link rel="alternate" type="application/json" href="/posts.json"></head>'
    }.each do |name, html|
      it "claims a page whose only alternate is #{name}" do
        expect(described_class.articles?(Nokogiri::HTML5(html))).to be true
      end
    end

    it 'claims pages that advertise an RSS 1.0 (RDF) alternate' do
      doc = Nokogiri::HTML5('<html><head><link rel="alternate" type="application/rdf+xml" href="/x"></head></html>')

      expect(described_class.articles?(doc)).to be true
    end

    it 'does not claim pages without feed hints' do
      doc = Nokogiri::HTML5('<html><body><p>No feeds</p></body></html>')
      expect(described_class.articles?(doc)).to be false
    end

    it 'does not claim non-document bodies' do
      expect(described_class.articles?(nil)).to be false
    end

    it 'does not claim a raw HTML string that carries a feed hint' do
      html = '<link rel="alternate" type="application/rss+xml" href="/feed.xml">'

      expect(described_class.articles?(html)).to be false
    end

    it 'does not claim alternates that are neither feed-typed nor feed-shaped' do
      doc = Nokogiri::HTML5('<html><head><link rel="alternate" type="text/html" href="/about"></head></html>')

      expect(described_class.articles?(doc)).to be false
    end
  end

  describe '#extractable?' do
    it 'delegates to articles? for the parsed body' do
      expect(described_class.new(parsed_body, url: page_url)).to be_extractable
    end

    it 'is false for a body without feed hints' do
      doc = Nokogiri::HTML5('<html><body><p>No feeds</p></body></html>')

      expect(described_class.new(doc, url: page_url)).not_to be_extractable
    end
  end

  describe '#initialize' do
    let(:session) { instance_double(Html2rss::RequestSession) }

    it 'forwards the parsed body and an absolute Url to discovery', :aggregate_failures do
      allow(Html2rss::Syndication::Discovery).to receive(:best_feed_response).and_return(nil)

      described_class.new(parsed_body, url: 'https://example.com/blog/', request_session: session).to_a

      expect(Html2rss::Syndication::Discovery).to have_received(:best_feed_response).with(
        hash_including(page_url: Html2rss::Url.from_absolute('https://example.com/blog/'), parsed_body:)
      )
    end
  end

  describe '#fetch_feed' do
    let(:session) { instance_double(Html2rss::RequestSession) }
    let(:scraper) { described_class.new(parsed_body, url: page_url, request_session: session) }
    let(:feed_response) do
      Html2rss::RequestService::Response.new(
        body: '<?xml version="1.0"?><rss version="2.0"><channel><title>Show</title>' \
              '<item><title>Episode one</title><link>https://podhost.example.net/show/1</link></item></channel></rss>',
        headers: { 'content-type' => 'application/rss+xml' },
        url: Html2rss::Url.from_absolute('https://feeds.example.net/show.xml'), status: 200
      )
    end

    it 'passes the session, body, url and request slots to discovery', :aggregate_failures do
      allow(Html2rss::Syndication::Discovery).to receive(:best_feed_response).and_return(nil)

      expect(scraper.to_a).to eq([])
      expect(scraper.feed_url).to be_nil
      expect(Html2rss::Syndication::Discovery).to have_received(:best_feed_response).with(
        page_url:, request_session: session, parsed_body:, max_probes: 1
      )
    end

    it 'reads the discovered feed and holds where, the provenance Cleanup admits its domain by', :aggregate_failures do
      allow(Html2rss::Syndication::Discovery).to receive(:best_feed_response).and_return(feed_response)

      expect(scraper.feed_url).to be_nil
      expect(scraper.map { _1[:url].to_s }).to eq(%w[https://podhost.example.net/show/1])
      expect(scraper.feed_url).to eq(feed_response.url)
    end

    it 'logs a structured warning and reads nothing when the feed cannot be fetched', :aggregate_failures do
      allow(Html2rss::Syndication::Discovery).to receive(:best_feed_response).and_raise(Html2rss::Error, 'boom')
      allow(Html2rss::Log).to receive(:warn)

      expect(scraper.to_a).to eq([])
      expect(scraper.feed_url).to be_nil
      expect(Html2rss::Log).to have_received(:warn).with(
        { event_name: 'auto_source.native_feed.failed', host: 'example.com', error_class: 'Html2rss::Error',
          message: "#{described_class}: host=example.com failed (Html2rss::Error: boom)" }.to_json
      )
    end

    it 'propagates contract errors raised by discovery' do
      allow(Html2rss::Syndication::Discovery).to receive(:best_feed_response).and_raise(Html2rss::RequestService::Context::InvalidError)

      expect { scraper.to_a }.to raise_error(Html2rss::ContractError)
    end

    it 'does not run discovery without a request session', :aggregate_failures do
      allow(Html2rss::Syndication::Discovery).to receive(:best_feed_response)

      expect(described_class.new(parsed_body, url: page_url).to_a).to eq([])
      expect(Html2rss::Syndication::Discovery).not_to have_received(:best_feed_response)
    end
  end

  describe '#channel' do
    let(:session) { instance_double(Html2rss::RequestSession) }
    let(:feed_response) do
      Html2rss::RequestService::Response.new(
        body: <<~XML,
          <?xml version="1.0"?>
          <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
            <channel><title>Show</title><link>https://example.com/</link><description>d</description>
              <itunes:author>Show Host</itunes:author>
              <item><title>Episode</title><link>https://example.com/posts/1</link></item>
            </channel>
          </rss>
        XML
        headers: { 'content-type' => 'application/rss+xml' },
        url: Html2rss::Url.from_absolute('https://example.com/feed.xml'),
        status: 200
      )
    end

    it 'holds what the followed feed states once its items are read', :aggregate_failures do
      allow(session).to receive(:follow_up).and_return(feed_response)
      scraper = described_class.new(parsed_body, url: page_url, request_session: session)

      expect(scraper.channel).to be_nil
      scraper.to_a
      expect(scraper.channel.author).to eq('Show Host')
    end

    it 'is nil when no feed was read' do
      scraper = described_class.new(parsed_body, url: page_url)
      scraper.to_a

      expect(scraper.channel).to be_nil
    end
  end

  describe '#each' do
    let(:session) { instance_double(Html2rss::RequestSession) }
    let(:feed_body) do
      <<~XML
        <?xml version="1.0"?>
        <rss version="2.0">
          <channel>
            <title>Blog</title>
            <link>https://example.com/</link>
            <description>d</description>
            <item>
              <title>From feed</title>
              <link>https://example.com/posts/from-feed</link>
              <description>Native item</description>
            </item>
          </channel>
        </rss>
      XML
    end
    let(:feed_response) do
      Html2rss::RequestService::Response.new(
        body: feed_body,
        headers: { 'content-type' => 'application/rss+xml' },
        url: Html2rss::Url.from_absolute('https://example.com/feed.xml'),
        status: 200
      )
    end

    it 'yields articles parsed from the discovered native feed', :aggregate_failures do
      allow(session).to receive(:follow_up).and_return(feed_response)

      articles = described_class.new(parsed_body, url: page_url, request_session: session).to_a

      expect(articles.size).to eq(1)
      expect(articles.first[:title]).to eq('From feed')
      expect(articles.first[:url].to_s).to eq('https://example.com/posts/from-feed')
    end

    it 'yields articles from an RSS 1.0 (RDF) feed advertised by the page', :aggregate_failures do
      page = Nokogiri::HTML5(<<~HTML)
        <html><head><link rel="alternate" type="application/rdf+xml" href="/feed.rdf"></head><body></body></html>
      HTML
      rdf_response = Html2rss::RequestService::Response.new(
        body: File.read('spec/fixtures/syndication/rss1_dc_date.xml'),
        headers: { 'content-type' => 'application/rdf+xml' },
        url: Html2rss::Url.from_absolute('https://example.com/feed.rdf'),
        status: 200
      )
      allow(session).to receive(:follow_up).and_return(rdf_response)

      articles = described_class.new(page, url: page_url, request_session: session).to_a

      expect(articles.map { |article| article[:title] }).to eq(['First RDF post', 'Second RDF post'])
    end

    it 'returns an enumerator without a block' do
      expect(described_class.new(parsed_body, url: page_url, request_session: session).each).to be_a(Enumerator)
    end

    it 'logs and yields nothing when discovery finds no feed', :aggregate_failures do
      allow(Html2rss::Log).to receive(:info)
      allow(Html2rss::Syndication::Discovery).to receive(:best_feed_response).and_return(nil)

      articles = described_class.new(parsed_body, url: page_url, request_session: session).to_a

      expect(articles).to eq([])
      expect(Html2rss::Syndication::Discovery).to have_received(:best_feed_response).with(
        hash_including(max_probes: described_class.request_slots)
      )
      expect(Html2rss::Log).to have_received(:info).with(
        a_string_including('item_count=0', 'fallback=true')
      )
    end

    it 'swallows discovery errors and yields nothing', :aggregate_failures do
      allow(Html2rss::Log).to receive(:warn)
      allow(Html2rss::Syndication::Discovery).to receive(:best_feed_response)
        .and_raise(Html2rss::Error, 'Network error')

      articles = described_class.new(parsed_body, url: page_url, request_session: session).to_a

      expect(articles).to eq([])
      expect(Html2rss::Log).to have_received(:warn).with(
        a_string_including('failed (Html2rss::Error: Network error)')
      )
    end

    it 'yields nothing without a request session' do
      expect(described_class.new(parsed_body, url: page_url).to_a).to eq([])
    end

    it 'logs the items event with the discovered item count', :aggregate_failures do
      allow(Html2rss::Log).to receive(:info)
      allow(session).to receive(:follow_up).and_return(feed_response)

      described_class.new(parsed_body, url: page_url, request_session: session).to_a

      expect(Html2rss::Log).to have_received(:info).with(
        {
          event_name: 'auto_source.native_feed.items',
          host: 'example.com',
          message: 'Html2rss::AutoSource::Scraper::NativeFeed: host=example.com item_count=1 fallback=false'
        }.to_json
      )
    end

    it 'logs the empty event when discovery yields no feed', :aggregate_failures do
      allow(Html2rss::Log).to receive(:info)
      allow(Html2rss::Syndication::Discovery).to receive(:best_feed_response).and_return(nil)

      described_class.new(parsed_body, url: page_url, request_session: session).to_a

      expect(Html2rss::Log).to have_received(:info).with(
        {
          event_name: 'auto_source.native_feed.empty',
          host: 'example.com',
          message: 'Html2rss::AutoSource::Scraper::NativeFeed: host=example.com item_count=0 fallback=true'
        }.to_json
      )
    end
  end
end

# rubocop:enable RSpec/ExampleLength
