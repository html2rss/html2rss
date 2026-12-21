# frozen_string_literal: true

# The native-feed probe costs extra requests; with it off, Html2rss.test costs what Html2rss.feed_result costs.
RSpec.describe Html2rss::Curation::Test, '.call' do # rubocop:disable RSpec/SpecFilePathFormat
  let(:url) { 'https://example.com/blog' }
  let(:page) { File.read(File.expand_path('../../../../fixtures/local_feed_test.html', __dir__)) }
  let(:advertising_page) do
    page.sub('</head>', '<link rel="alternate" type="application/rss+xml" href="/feed.xml"></head>')
  end
  let(:feed_xml) do
    '<?xml version="1.0"?><rss version="2.0"><channel><title>T</title><link>https://example.com</link>' \
      '<description>d</description><item><title>One</title><link>https://example.com/1</link></item></channel></rss>'
  end
  let(:configs) do
    {
      'automatic' => { channel: { url:, title: 'Blog' }, auto_source: {}, strategy: :default },
      'selectors' => {
        channel: { url:, title: 'Blog', time_zone: 'UTC' }, strategy: :default,
        selectors: { items: { selector: 'div.item', enhance: false }, title: { selector: 'h2' },
                     url: { selector: 'a', extractor: 'href' } }
      }
    }
  end

  def serve(body, feed:)
    stub_request(:any, %r{\Ahttps://example\.com/}).to_return(status: 404)
    stub_request(:get, url).to_return(status: 200, body:, headers: { 'content-type' => 'text/html' })
    return unless feed

    stub_request(:get, 'https://example.com/feed.xml')
      .to_return(status: 200, body: feed_xml, headers: { 'content-type' => 'application/rss+xml' })
  end

  def request_count
    WebMock::RequestRegistry.instance.requested_signatures.hash.values.sum
  end

  def counted
    WebMock.reset_executed_requests!
    result = yield
    [result, request_count]
  end

  { 'a page that advertises a feed' => :advertising_page, 'a page that advertises none' => :page }.each do |label, body|
    %w[automatic selectors].each do |kind| # rubocop:disable Performance/CollectionLiteralInLoop
      it "makes the requests Html2rss.feed_result makes with probe_native_feed off, on #{label} (#{kind})",
         :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one comparison
        serve(public_send(body), feed: body == :advertising_page)
        config = configs.fetch(kind)

        _, direct = counted { Html2rss.feed_result(config) }
        off, without_probe = counted { Html2rss.test(config, probe_native_feed: false) }
        on, with_probe = counted { Html2rss.test(config) }

        expect(without_probe).to eq(direct)
        expect(with_probe).to be >= without_probe
        expect(off.quality_report.native_feed).to be_nil
        expect(off.quality_report.warnings).not_to include(:native_feed_present)
        expect(on.quality_report.native_feed.nil?).to eq(body == :page)
        RSpec.configuration.reporter.message("#{label} (#{kind}): feed_result=#{direct} off=#{without_probe} " \
                                             "on=#{with_probe}")
      end
    end
  end
end
