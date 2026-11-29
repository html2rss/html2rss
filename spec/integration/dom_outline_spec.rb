# frozen_string_literal: true

require 'spec_helper'

# A zero-item verb hands the agent the page's repeated containers, so it can fix the selector without refetching.
# rubocop:disable-next RSpec/DescribeClass -- integration spec over the three verbs; lives under spec/integration/
RSpec.describe 'Zero-item dom_outline' do
  let(:url) { 'https://example.com/blog' }
  let(:html) do
    entries = (1..4).map { |i| "<div class='entry-header'><a href='/blog/post-#{i}'>Post #{i}</a></div>" }.join
    "<html><head><title>Blog</title></head><body><main>#{entries}</main></body></html>"
  end
  let(:test_config) do
    { channel: { url:, title: 'Blog' },
      selectors: { items: { selector: items_selector, enhance: false }, title: { selector: 'a' },
                   url: { selector: 'a', extractor: 'href' } } }
  end
  let(:outline) { Html2rss.test(test_config, strategy: :default).to_h[:dom_outline] }

  before do
    allow(Html2rss::RequestService).to receive(:execute).and_return(
      Html2rss::RequestService::Response.new(
        body: html, url: Html2rss::Url.from_absolute(url), headers: { 'content-type': 'text/html' }
      )
    )
  end

  context 'when the items selector matches nothing' do
    let(:items_selector) { 'h3.post-title' }

    it 'lists the real container among the candidates', :aggregate_failures do
      expect(outline).to include(a_hash_including(selector: 'div.entry-header', count: 4, href: '/blog/post-1'))
      expect(outline.size).to be <= Html2rss::Curation::DomOutline::MAX_CANDIDATES
      expect(JSON.generate(outline).bytesize).to be <= Html2rss::Curation::DomOutline::MAX_BYTES
    end

    it 'reaches the MCP envelope with guidance naming it', :aggregate_failures do
      envelope = Html2rss::MCP::Outcome.test(Html2rss.test(test_config, strategy: :default)).to_h

      expect(envelope[:payload]).to include(dom_outline: outline)
      expect(envelope[:guidance]).to include('payload.dom_outline')
    end
  end

  context 'when the items selector matches' do
    let(:items_selector) { 'div.entry-header' }

    it 'carries no outline', :aggregate_failures do
      result = Html2rss.test(test_config, strategy: :default)

      expect(result.item_count).to eq(4)
      expect(result.to_h).not_to have_key(:dom_outline)
    end
  end
end
