# frozen_string_literal: true

require 'open3'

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

  # A gem that loaded uri/whatwg_parser before html2rss must be undone too, and the constants +URI.parser=+ rebuilds
  # must match a process that never loaded it. Runs in a fresh Ruby process, so the swap happens at load time.
  describe 'when uri/whatwg_parser loads before html2rss' do
    let(:script) do
      <<~RUBY
        require 'uri'
        snapshot = -> { [URI::PARSER.class, URI::Parser, defined?(URI::REGEXP).inspect, URI::PARSER.regexp.keys.to_h { |k| [k, URI.const_get(k)] }] }
        baseline = snapshot.call
        require 'uri/whatwg_parser'
        require 'html2rss'
        puts [
          URI::DEFAULT_PARSER.equal?(URI::RFC3986_PARSER),
          URI::PARSER.equal?(URI::RFC3986_PARSER),
          snapshot.call == baseline,
          URI.parse('https://:443').port
        ].inspect
      RUBY
    end

    it 'restores stdlib RFC 3986 and the constants of a process without the gem' do
      out, status = Open3.capture2e(RbConfig.ruby, '-I', File.expand_path('../../../lib', __dir__), '-e', script)

      expect([status.success?, out.lines.last&.strip]).to eq([true, '[true, true, true, 443]'])
    end
  end
end
