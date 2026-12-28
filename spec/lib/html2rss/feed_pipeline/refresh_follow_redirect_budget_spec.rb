# frozen_string_literal: true

require 'spec_helper'

# HTTP redirects and followed meta refreshes share one +request.max_redirects+ budget per chain.
RSpec.describe Html2rss::FeedPipeline::RefreshFollow do
  let(:origin) { 'https://example.com' }
  let(:listing_html) do
    articles = (1..8).map do |i|
      "<article><h2><a href='#{origin}/news/post-#{i}-about-something-long'>Post #{i} about something long enough" \
        "</a></h2><p>Summary text number #{i} that is reasonably long to look like an excerpt of it.</p></article>"
    end
    "<html><head><title>News</title></head><body><main>#{articles.join}</main></body></html>"
  end
  let(:result) do
    Html2rss::FeedPipeline.new(
      { channel: { url: "#{origin}/" }, strategy: :default, auto_source: {}, request: { max_redirects: 3 } }
    ).to_result
  end

  def stub_hops(*paths)
    paths.each_cons(2) do |from, to|
      stub_request(:get, "#{origin}#{from}").to_return(status: 301, headers: { 'Location' => "#{origin}#{to}" })
    end
  end

  before do
    allow(Html2rss::Log).to receive(:warn).and_return(true)
    stub_request(:get, "#{origin}/a").to_return(
      status: 200, headers: { 'Content-Type' => 'text/html' },
      body: '<html><head><meta http-equiv="refresh" content="0;url=/b"></head></html>'
    )
    stub_request(:get, "#{origin}/news/").to_return(status: 200, body: listing_html,
                                                    headers: { 'Content-Type' => 'text/html' })
  end

  it 'follows a chain of HTTP and meta-refresh hops that totals max_redirects' do
    stub_hops('/', '/a')
    stub_hops('/b', '/news/')

    expect(result.to_rss.items.size).to eq(8)
  end

  it 'raises RedirectLimitReached when HTTP and meta-refresh hops total max_redirects + 1' do
    stub_hops('/', '/a')
    stub_hops('/b', '/c', '/news/')

    expect { result }.to raise_error(Html2rss::RequestService::RedirectLimitReached)
  end
end
