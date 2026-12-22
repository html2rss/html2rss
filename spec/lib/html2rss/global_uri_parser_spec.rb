# frozen_string_literal: true

# uri-whatwg_parser installs itself as the process-wide URI parser when required; html2rss puts stdlib's back
# (see the top of lib/html2rss/url.rb) so HTTPX, Rack and other libraries keep the rules they were written for.
RSpec.describe 'the global URI parser after require "html2rss"' do # rubocop:disable RSpec/DescribeClass
  it 'is stdlib RFC 3986, not the WHATWG parser', :aggregate_failures do
    expect(URI::DEFAULT_PARSER).to equal(URI::RFC3986_PARSER)
    expect(URI::PARSER).to equal(URI::RFC3986_PARSER)
    expect(URI::Parser).to eq(URI::RFC3986_Parser)
  end

  it 'still parses a host-less authority the way stdlib does', :aggregate_failures do
    uri = URI.parse('https://:443')

    expect(uri.host).to eq('')
    expect(uri.port).to eq(443)
  end

  it 'keeps the WHATWG parser available to Html2rss::Url only', :aggregate_failures do
    expect(URI::WHATWG_PARSER).to be_a(URI::WhatwgParser)
    expect(Html2rss::Url.from_absolute('https://Example.com/a/../b').to_s).to eq('https://example.com/b')
    expect(URI.parse('https://Example.com/a/../b').to_s).to eq('https://Example.com/a/../b')
  end
end
