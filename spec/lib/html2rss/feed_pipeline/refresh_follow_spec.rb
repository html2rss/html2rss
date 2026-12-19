# frozen_string_literal: true

require 'spec_helper'

# rubocop:disable RSpec/MultipleMemoizedHelpers

# A page that yields no articles and refreshes elsewhere is a redirect stub: the pipeline follows the refresh,
# charges it as a redirect, and never follows from a page that has articles. Transport is stubbed per URL.
RSpec.describe Html2rss::FeedPipeline::RefreshFollow do
  let(:origin) { 'https://example.com' }
  let(:html_headers) { { 'content-type' => 'text/html; charset=utf-8' } }
  let(:listing_html) do
    articles = (1..8).map do |i|
      "<article><h2><a href='#{origin}/news/post-#{i}-about-something-long'>Post #{i} about something long enough" \
        "</a></h2><p>Summary text number #{i} that is reasonably long to look like an excerpt of it.</p></article>"
    end
    "<html><head><title>News</title></head><body><main>#{articles.join}</main></body></html>"
  end
  let(:strategy) { :default }
  # Entry fetches of a run that yields nothing: the :auto chain tries each of its two strategies once.
  let(:entry_fetches) { strategy == :auto ? 2 : 1 }
  let(:max_redirects) { 5 }
  let(:requests) { [] }
  let(:pages) { {} }
  let(:raw_config) do
    { channel: { url: "#{origin}/" }, strategy:, auto_source: {}, request: { max_redirects: } }
  end
  let(:result) { Html2rss::FeedPipeline.new(raw_config).to_result }

  def stub_page(path, body)
    url = "#{origin}#{path}"
    pages[url] = Html2rss::RequestService::Response.new(
      body:, url: Html2rss::Url.from_absolute(url), headers: html_headers, status: 200
    )
  end

  def stub_refresh(path, target, delay: 0)
    stub_page(path, "<html><head><meta http-equiv=\"refresh\" content=\"#{delay};url=#{target}\"></head></html>")
  end

  before do
    allow(Html2rss::Log).to receive(:info)
    allow(Html2rss::Log).to receive(:warn).and_return(true)
    allow(Html2rss::Log).to receive(:debug)
    allow(Html2rss::RequestService).to receive(:execute) do |ctx, **|
      ctx.budget.consume!
      requests << ctx.url.to_s
      pages.fetch(ctx.url.to_s) { raise Html2rss::RequestService::ConnectionFailed, 'no response' }
    end
  end

  shared_examples 'a refresh follower' do
    context 'when the page yields no articles and refreshes to a page with articles' do
      before do
        stub_refresh('/', '/news/')
        stub_page('/news/', listing_html)
      end

      it 'yields the articles of the refreshed page', :aggregate_failures do
        expect(result.to_rss.items.size).to eq(8)
        expect(requests.first(2)).to eq(["#{origin}/", "#{origin}/news/"])
      end
    end

    context 'when the page yields articles and also refreshes' do
      before do
        stub_page('/', listing_html.sub('<head>', '<head><meta http-equiv="refresh" content="0;url=/elsewhere/">'))
        stub_page('/elsewhere/', '<html><body><p>nothing</p></body></html>')
      end

      it 'keeps its own articles and does not follow', :aggregate_failures do
        expect(result.to_rss.items.size).to eq(8)
        expect(requests).not_to include("#{origin}/elsewhere/")
      end
    end

    context 'when the page refreshes to itself' do
      before { stub_refresh('/', "#{origin}/", delay: 5) }

      it 'is scraped once and not followed', :aggregate_failures do
        expect { result }.to raise_error(Html2rss::NoItemsError)
        expect(requests.count("#{origin}/")).to eq(entry_fetches)
      end
    end

    context 'when the refresh target is not http(s)' do
      before { stub_refresh('/', 'javascript:alert(1)') }

      it 'does not follow it', :aggregate_failures do
        expect { result }.to raise_error(Html2rss::NoItemsError)
        expect(requests.count("#{origin}/")).to eq(entry_fetches)
      end
    end

    context 'when a refresh chain is longer than max_redirects' do
      let(:max_redirects) { 2 }

      before { (0..5).each { stub_refresh("/#{_1}/", "/#{_1 + 1}/") } && stub_refresh('/', '/1/') }

      it 'raises the redirect limit error of an HTTP redirect chain', :aggregate_failures do
        expect { result }.to raise_error(Html2rss::RequestService::RedirectLimitReached) { |error|
          expect(error.kind).to eq(:budget)
        }
        expect(requests).to eq(%W[#{origin}/ #{origin}/1/ #{origin}/2/])
      end
    end

    context 'when refreshes loop between two pages' do
      before do
        stub_refresh('/', '/b/')
        stub_refresh('/b/', '/')
      end

      it 'stops at the first repeated page', :aggregate_failures do
        expect { result }.to raise_error(Html2rss::NoItemsError)
        expect([requests.count("#{origin}/"), requests.count("#{origin}/b/")]).to eq([entry_fetches] * 2)
      end
    end
  end

  context 'with the :auto strategy' do
    let(:strategy) { :auto }

    it_behaves_like 'a refresh follower'
  end

  context 'with a pinned strategy' do
    let(:strategy) { :default }

    it_behaves_like 'a refresh follower'
  end
end

# rubocop:enable RSpec/MultipleMemoizedHelpers
