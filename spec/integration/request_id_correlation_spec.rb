# frozen_string_literal: true

require 'spec_helper'
require 'climate_control'

# One caller request ID across a feed build: every Botasaurus POST carries it, each with its own suffix.
RSpec.describe 'Request ID correlation' do # rubocop:disable RSpec/DescribeClass
  let(:config) do
    {
      channel: { url: 'https://example.com/news' }, strategy: :botasaurus,
      selectors: {
        items: { selector: 'article', pagination: { strategy: 'url_template', param: 'page', max_pages: 2 } },
        title: { selector: 'h1' }, url: { selector: 'a', extractor: 'href' }
      }
    }
  end
  let(:sent_ids) { [] }

  before do
    stub_request(:post, 'http://localhost:4010/scrape').to_return do |req|
      sent_ids << req.headers.fetch('X-Request-Id')
      page = JSON.parse(req.body).fetch('url')
      item = sent_ids.size
      html = "<html><body><article><h1>Item #{item}</h1><a href=\"/#{item}\">a</a></article></body></html>"
      body = { final_url: page, status_code: 200, html:, xhr_responses: [], diagnostics: { request_id: sent_ids.last } }
      { status: 200, body: JSON.generate(body), headers: { 'Content-Type' => 'application/json' } }
    end
  end

  around do |example|
    ClimateControl.modify(BOTASAURUS_SCRAPER_URL: 'http://localhost:4010') { example.run }
  end

  it 'sends the caller ID on every POST of the build, with a distinct suffix each', :aggregate_failures do
    result = Html2rss.feed_result(config, request_id: 'web-1a2b')

    expect(sent_ids.size).to be >= 2
    expect(sent_ids).to all(match(/\Aweb-1a2b\.[0-9a-f]{8}\z/))
    expect(sent_ids.uniq).to eq(sent_ids)
    expect(result.to_rss.items.size).to eq(sent_ids.size)
  end

  it 'sends a fresh UUID per POST without a caller ID', :aggregate_failures do
    Html2rss.feed_result(config)

    expect(sent_ids).not_to be_empty
    expect(sent_ids).to all(match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/))
    expect(sent_ids.uniq).to eq(sent_ids)
  end
end
