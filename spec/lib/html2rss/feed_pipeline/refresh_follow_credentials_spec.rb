# frozen_string_literal: true

require 'spec_helper'
require 'climate_control'

# A hostile page can refresh to any host: caller credentials (Authorization, Cookie, configured cookies) stay
# with the configured origin, on the plain transport and on the Botasaurus request alike.
# rubocop:disable RSpec/MultipleMemoizedHelpers, RSpec/ExampleLength
RSpec.describe Html2rss::FeedPipeline::RefreshFollow, 'credentials' do # rubocop:disable RSpec/DescribeMethod
  # IP literals keep the public-network check off DNS.
  let(:hostile) { 'https://8.8.8.8' }
  let(:stub_page) { '<html><head><meta http-equiv="refresh" content="0;url=https://8.8.8.8/x"></head></html>' }
  let(:listing_html) do
    articles = (1..8).map do |i|
      "<article><h2><a href='#{hostile}/news/post-#{i}-about-something-long'>Post #{i} about something long enough" \
        "</a></h2><p>Summary text number #{i} that is reasonably long to look like an excerpt of it.</p></article>"
    end
    "<html><head><title>News</title></head><body><main>#{articles.join}</main></body></html>"
  end
  let(:raw_config) do
    {
      channel: { url: 'https://93.184.216.34/' }, strategy:, auto_source: {},
      headers: { 'Authorization' => 'Bearer secret', 'Cookie' => 'sid=secret', 'X-Api-Key' => 'secret' }
    }
  end
  let(:result) { Html2rss::FeedPipeline.new(raw_config).to_result }

  before { allow(Html2rss::Log).to receive(:warn).and_return(true) }

  context 'with the default strategy' do
    let(:strategy) { :default }
    let(:hostile_headers) { [] }

    before do
      stub_request(:get, 'https://93.184.216.34/').with(headers: { 'Authorization' => 'Bearer secret' })
                                                  .to_return(status: 200, body: stub_page,
                                                             headers: { 'Content-Type' => 'text/html' })
      stub_request(:get, "#{hostile}/x").to_return do |request|
        hostile_headers << request.headers
        { status: 200, body: listing_html, headers: { 'Content-Type' => 'text/html' } }
      end
    end

    it 'sends neither Authorization nor Cookie to the refresh target', :aggregate_failures do
      expect(result.to_rss.items.size).to eq(8)
      expect(hostile_headers.size).to eq(1)
      expect(hostile_headers.first.keys.map(&:downcase)).not_to include('authorization', 'cookie')
    end
  end

  context 'with the Botasaurus strategy' do
    let(:strategy) { :botasaurus }
    let(:scrapes) { [] }

    def scrape_response(url, html)
      { url:, final_url: url, status_code: 200, headers: { 'content-type' => 'text/html' }, html:,
        metadata_error: nil, xhr_responses: [], diagnostics: { request_id: 'id', attempts: 1, challenge: {} } }
    end

    around do |example|
      ClimateControl.modify(BOTASAURUS_SCRAPER_URL: 'http://localhost:4010') { example.run }
    end

    before do
      stub_request(:post, 'http://localhost:4010/scrape').to_return do |request|
        payload = JSON.parse(request.body)
        scrapes << payload
        html = payload['url'] == 'https://93.184.216.34/' ? stub_page : listing_html
        { status: 200, body: JSON.generate(scrape_response(payload['url'], html)),
          headers: { 'Content-Type' => 'application/json' } }
      end
    end

    it 'sends no caller headers for the refresh target', :aggregate_failures do
      expect(result.to_rss.items.size).to eq(8)
      entry, followed = scrapes
      expect(entry).to include('headers' => hash_including('Authorization' => 'Bearer secret',
                                                           'Cookie' => 'sid=secret'))
      expect(followed['url']).to eq("#{hostile}/x")
      expect(followed.fetch('headers', {}).keys.map(&:downcase)).not_to include('authorization', 'cookie', 'x-api-key')
    end
  end
end

# rubocop:enable RSpec/MultipleMemoizedHelpers, RSpec/ExampleLength
