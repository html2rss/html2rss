# frozen_string_literal: true

require 'spec_helper'
require 'climate_control'

# Every URL-based entry point accepts the same +request:+ hash as config-based +feed_result+.
RSpec.describe 'URL-based request option parity' do # rubocop:disable RSpec/DescribeClass, RSpec/MultipleDescribes
  let(:url) { 'https://example.com/blog' }
  let(:request) { { botasaurus: { caller: 'create' } } }
  let(:html) do
    posts = Array.new(4) do |i|
      "<article><h2><a href=\"/p/#{i}\">Post number #{i} title</a></h2><p>Summary #{i}</p></article>"
    end
    "<html><head><title>Blog</title></head><body><main>#{posts.join}</main></body></html>"
  end
  let(:payload) do
    { final_url: url, status_code: 200, html:, xhr_responses: [], diagnostics: { request_id: 'r' } }
  end

  before do
    stub_request(:post, 'http://localhost:4010/scrape')
      .to_return(status: 200, body: JSON.generate(payload), headers: { 'Content-Type' => 'application/json' })
  end

  around do |example|
    ClimateControl.modify(BOTASAURUS_SCRAPER_URL: 'http://localhost:4010') { example.run }
  end

  def expect_caller_posted
    expect(WebMock).to have_requested(:post, 'http://localhost:4010/scrape')
      .with { |req| JSON.parse(req.body)['caller'] == 'create' }.at_least_once
  end

  {
    inspect: ->(url, request) { Html2rss.inspect(url, strategy: :botasaurus, request:) },
    recon: ->(url, request) { Html2rss.recon(url, strategy: :botasaurus, request:) },
    capture: ->(url, request) { Html2rss.capture(url, strategy: :botasaurus, request:) },
    scrape: ->(url, request) { Html2rss.scrape(url, strategy: :botasaurus, request:) },
    batch_inspect: ->(url, request) { Html2rss.batch_inspect([url], strategy: :botasaurus, request:) },
    batch_recon: ->(url, request) { Html2rss.batch_recon([url], strategy: :botasaurus, request:) },
    batch_scrape: ->(url, request) { Html2rss.batch_scrape([url], strategy: :botasaurus, request:) }
  }.each do |name, call|
    describe "Html2rss.#{name}" do
      it 'forwards request.botasaurus.caller to the Botasaurus POST body' do
        call.call(url, request)

        expect_caller_posted
      end

      it 'rejects an invalid request option through the config validator', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        result = begin
          call.call(url, { botasaurus: { caller: 1 } })
        rescue Html2rss::Error => error
          error
        end

        rejected = result.is_a?(Html2rss::Error) ? result.message : JSON.generate(result.to_h)
        expect(rejected).to include('caller')
        expect(WebMock).not_to have_requested(:post, 'http://localhost:4010/scrape')
      end
    end
  end

  describe 'inspect request controls' do
    let(:sessions) { [] }

    before do
      allow(Html2rss::RequestSession).to receive(:build).and_wrap_original do |original, **args|
        sessions << { requests: args[:budget].remaining_requests, redirects: args[:config].max_redirects }
        original.call(**args)
      end
    end

    it 'forwards max_requests and max_redirects to the probe session', :aggregate_failures do
      Html2rss.inspect(url, strategy: :botasaurus, max_requests: 3, max_redirects: 1)

      expect(sessions.first[:requests]).to eq(3)
      expect(sessions.first[:redirects]).to eq(1)
    end

    it 'forwards the request-hash controls and lets the keywords win', :aggregate_failures do
      Html2rss.batch_inspect([url], strategy: :botasaurus, max_requests: 4,
                                    request: { max_requests: 9, max_redirects: 2 })

      expect(sessions.first[:requests]).to eq(4)
      expect(sessions.first[:redirects]).to eq(2)
    end
  end

  it 'fans the same request out to every URL of a batch', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
    urls = %w[https://example.com/a https://example.com/b]
    Html2rss.batch_scrape(urls, strategy: :botasaurus, request:)
    Html2rss.batch_inspect(urls, strategy: :botasaurus, request:)

    expect(WebMock).to have_requested(:post, 'http://localhost:4010/scrape')
      .with { |req| JSON.parse(req.body).values_at('url', 'caller') in [%r{/a\z}, 'create'] }.at_least_once
    expect(WebMock).to have_requested(:post, 'http://localhost:4010/scrape')
      .with { |req| JSON.parse(req.body).values_at('url', 'caller') in [%r{/b\z}, 'create'] }.at_least_once
  end

  it 'keeps secret request headers out of the capture result', :aggregate_failures do
    result = Html2rss.capture(url, strategy: :botasaurus, request: { headers: { 'Authorization' => 'secret-x' } })

    expect(result.yaml).not_to include('secret-x')
    expect(result.config.to_s).not_to include('secret-x')
    expect(result.to_h.to_s).not_to include('secret-x')
  end

  it 'keeps caller out of the emitted capture config' do
    config = Html2rss.capture(url, strategy: :botasaurus, request:).config

    expect(config.to_s).not_to include('caller')
  end
end

RSpec.describe Html2rss::Config::AutoSourceRequest, '#to_config request merge' do
  let(:url) { 'https://example.com/blog' }

  it 'lets shortcut controls win over the request hash' do
    request = { max_requests: 9, botasaurus: { caller: 'create' } }
    config = described_class.from_shortcut(url, strategy: :default, max_requests: 2, request:).to_config

    expect(config[:request]).to eq(max_requests: 2, botasaurus: { caller: 'create' })
  end

  it 'treats string keys like symbols, so a shortcut control still wins over them' do
    config = described_class.from_shortcut(url, strategy: :default, max_requests: 2,
                                                request: { 'max_requests' => 3, 'max_redirects' => 1 }).to_config

    expect(config[:request]).to eq(max_requests: 2, max_redirects: 1)
  end
end
