# frozen_string_literal: true

require 'spec_helper'

# rubocop:disable RSpec/MultipleMemoizedHelpers, RSpec/ExampleLength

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
  # What the :botasaurus hop of an :auto run sees; the plain pages when nil.
  let(:botasaurus_pages) { nil }
  let(:raw_config) do
    { channel: { url: "#{origin}/" }, strategy:, auto_source: {}, request: { max_redirects: } }
  end
  let(:result) { Html2rss::FeedPipeline.new(raw_config).to_result }

  def page_for(url, body, status: 200, final_url: url)
    Html2rss::RequestService::Response.new(
      body:, url: Html2rss::Url.from_absolute(final_url), headers: html_headers, status:
    )
  end

  def stub_page(path, body, **)
    pages["#{origin}#{path}"] = page_for("#{origin}#{path}", body, **)
  end

  def stub_refresh(path, target, delay: 0)
    stub_page(path, "<html><head><meta http-equiv=\"refresh\" content=\"#{delay};url=#{target}\"></head></html>")
  end

  before do
    allow(Html2rss::Log).to receive(:info)
    allow(Html2rss::Log).to receive(:warn).and_return(true)
    allow(Html2rss::Log).to receive(:debug)
    allow(Html2rss::RequestService).to receive(:execute) do |ctx, strategy: nil, **|
      strategy_name = strategy
      ctx.budget.consume!
      requests << ctx.url.to_s
      source = strategy_name == :botasaurus && botasaurus_pages ? botasaurus_pages : pages
      page = source.fetch(ctx.url.to_s) { raise Html2rss::RequestService::ConnectionFailed, 'no response' }
      raise page if page.is_a?(Exception)

      page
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

    context 'when the page refreshes to itself written with other escape case' do
      let(:raw_config) do
        { channel: { url: "#{origin}/a%2fb" }, strategy:, auto_source: {}, request: { max_redirects: } }
      end

      before { stub_refresh('/a%2fb', "#{origin}/a%2Fb", delay: 5) }

      it 'is scraped once and not followed', :aggregate_failures do
        expect { result }.to raise_error(Html2rss::NoItemsError)
        expect(requests.count("#{origin}/a%2Fb")).to eq(0)
      end
    end

    context 'when the page refreshes to a fragment of itself' do
      let(:max_redirects) { 0 }

      before { stub_refresh('/', '#top') }

      it 'is not followed and spends no redirect hop', :aggregate_failures do
        expect { result }.to raise_error(Html2rss::NoItemsError)
        expect(requests.count("#{origin}/")).to eq(entry_fetches)
      end
    end

    context 'when a page refreshes to its own path with a fragment' do
      before do
        stub_refresh('/page', '/page#x')
        pages["#{origin}/"] = page_for("#{origin}/", '<html><body></body></html>')
        raw_config[:channel][:url] = "#{origin}/page"
      end

      it 'is not followed', :aggregate_failures do
        expect { result }.to raise_error(Html2rss::NoItemsError)
        expect(requests).to all(eq("#{origin}/page"))
      end
    end

    context 'when the refresh names a different path with a fragment' do
      before do
        stub_refresh('/', '/news/#latest')
        stub_page('/news/', listing_html)
      end

      it 'is followed', :aggregate_failures do
        expect(result.to_rss.items.size).to eq(8)
        expect(requests.first(2)).to eq(["#{origin}/", "#{origin}/news/"])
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

    context 'when following the refresh fails' do
      let(:botasaurus_pages) { { "#{origin}/" => page_for("#{origin}/", listing_html) } }
      let(:failures) do
        {
          'an unreachable target' => Html2rss::RequestService::ConnectionFailed.new('unreachable'),
          'a denied target' => Html2rss::RequestService::PrivateNetworkDenied.new('private'),
          'a missing target' => page_for("#{origin}/gone/", 'Not Found', status: 404)
        }
      end

      before { stub_refresh('/', '/gone/') }

      it 'keeps the page read and carries on as without the refresh', :aggregate_failures do
        failures.each_value do |failure|
          pages["#{origin}/gone/"] = failure
          if strategy == :auto
            expect(Html2rss::FeedPipeline.new(raw_config).to_result.to_rss.items.size).to eq(8)
          else
            expect { Html2rss::FeedPipeline.new(raw_config).to_result }.to raise_error(Html2rss::NoItemsError)
          end
        end
      end

      it 'still raises when the target itself exceeds the redirect limit' do
        pages["#{origin}/gone/"] = Html2rss::RequestService::RedirectLimitReached.new('Too many redirects')

        expect { result }.to raise_error(Html2rss::RequestService::RedirectLimitReached)
      end
    end

    context 'when the refresh would drop from https to http' do
      before do
        stub_refresh('/', 'http://example.com/news/')
        pages['http://example.com/news/'] = page_for('http://example.com/news/', listing_html)
      end

      it 'does not follow it, as an HTTP redirect would not', :aggregate_failures do
        expect { result }.to raise_error(Html2rss::NoItemsError)
        expect(requests).not_to include('http://example.com/news/')
      end
    end

    context 'when the page was reached through a redirect and refreshes back to the requested URL' do
      before do
        pages["#{origin}/"] = page_for(
          "#{origin}/", '<html><head><meta http-equiv="refresh" content="0;url=/"></head></html>',
          final_url: "#{origin}/home"
        )
      end

      it 'does not follow it', :aggregate_failures do
        expect { result }.to raise_error(Html2rss::NoItemsError)
        expect(requests.count("#{origin}/")).to eq(entry_fetches)
      end
    end

    context 'when the refreshed page holds the articles' do
      before do
        stub_refresh('/', '/news/')
        stub_page('/news/', listing_html)
      end

      it 'reports the refreshed page as the scrape URL', :aggregate_failures do
        expect(result.status).to have_attributes(entry_url: "#{origin}/", scrape_url: "#{origin}/news/")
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

    context 'when the request budget leaves the browser hop its one slot' do
      let(:raw_config) { super().merge(request: { max_redirects:, max_requests: 2 }) }
      let(:botasaurus_pages) { { "#{origin}/" => page_for("#{origin}/", listing_html) } }

      before do
        stub_refresh('/', '/news/')
        stub_page('/news/', listing_html)
      end

      it 'does not let the refresh take it', :aggregate_failures do
        expect(result.to_rss.items.size).to eq(8)
        expect(result.status.selected_strategy).to eq(:botasaurus)
        expect(requests).to eq(["#{origin}/", "#{origin}/"])
      end
    end

    context 'when the refresh leads to a page that needs entry resolution' do
      let(:www) { 'https://www.example.com' }
      let(:nav) { %w[news blog articles latest posts].map { |path| "<a href='/#{path}/'>#{path}</a>" }.join }
      let(:weak_home) do
        "<html><head><title>Home</title></head><body><header><nav>#{nav}</nav></header>" \
          '<main><h1>Welcome</h1></main></body></html>'
      end

      before do
        stub_refresh('/', "#{www}/")
        pages["#{www}/"] = page_for("#{www}/", weak_home)
        pages["#{www}/news/"] = page_for("#{www}/news/", listing_html.gsub(origin, www))
      end

      it 'probes and reports the followed origin', :aggregate_failures do
        expect(result.to_rss.items.size).to eq(8)
        expect(result.status).to have_attributes(
          entry_url: "#{origin}/", scrape_url: "#{www}/news/",
          entry_resolution: hash_including(applied: true)
        )
      end
    end
  end

  context 'with a pinned strategy' do
    let(:strategy) { :default }

    it_behaves_like 'a refresh follower'
  end
end

# rubocop:enable RSpec/MultipleMemoizedHelpers, RSpec/ExampleLength
