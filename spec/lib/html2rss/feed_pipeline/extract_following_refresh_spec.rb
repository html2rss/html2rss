# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::FeedPipeline, '#extract_following_refresh' do
  # IP literals keep the public-network check off DNS.
  let(:entry) { 'https://93.184.216.34' }
  let(:followed) { 'https://8.8.8.8' }
  let(:config) do
    {
      strategy: :default, channel: { url: "#{entry}/" }, request: { max_requests: 4 },
      enrich: { article_metadata: true },
      selectors: { items: { selector: 'article' }, title: { selector: 'a' }, url: { selector: 'a', extractor: 'href' } }
    }
  end

  def stub_html(url, body)
    stub_request(:get, url).to_return(status: 200, body:, headers: { 'Content-Type' => 'text/html' })
  end

  before do
    stub_html("#{entry}/", %(<html><head><meta http-equiv="refresh" content="0;url=#{followed}/news"></head></html>))
    stub_html("#{followed}/news",
              '<html><body><article><a href="/2023/01/02/dated-story">Dated story</a></article></body></html>')
    stub_html("#{followed}/2023/01/02/dated-story", File.read('spec/fixtures/enrichment/article_full.html'))
  end

  it 'enriches the items of a cross-origin followed page with a session built for it', :aggregate_failures do
    outcome, result = described_class.new(config).to_outcome_and_result

    expect(outcome.articles.map { _1.url.to_s }).to eq(["#{followed}/2023/01/02/dated-story"])
    expect(outcome.articles.first.author).to eq('Ada Page')
    expect(result.status.to_h).to include(enriched: 1)
  end
end
