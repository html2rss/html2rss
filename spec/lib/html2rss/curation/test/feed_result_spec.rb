# frozen_string_literal: true

# One extraction behind both the quality report and the servable feed: +Html2rss.test(config).feed_result+ must be
# what +Html2rss.feed_result(config)+ returns for the same page, without a second fetch.
RSpec.describe Html2rss::Curation::Test::Result, '#feed_result' do # rubocop:disable RSpec/SpecFilePathFormat
  let(:url) { 'https://example.com/blog' }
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
  let(:build_date) { %r{<(lastBuildDate|dc:date)>[^<]*</\1>} }

  before do
    allow(Html2rss::Syndication::Discovery).to receive_messages(native_feed_url: nil, best_feed_url: nil)
    stub_request_service(File.expand_path('../../../../fixtures/local_feed_test.html', __dir__), url, 'text/html')
  end

  def without_build_date(rss) = rss.gsub(build_date, '')

  %w[automatic selectors].each do |kind|
    context "with #{kind == 'automatic' ? 'an automatic' : 'a selectors'} config" do
      let(:config) { configs.fetch(kind) }

      it 'renders the same RSS and JSON Feed as Html2rss.feed_result, from one fetch', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one comparison
        direct = Html2rss.feed_result(config)
        expect(Html2rss::RequestService).to have_received(:execute).once

        result = Html2rss.test(config)
        carried = result.feed_result

        expect(Html2rss::RequestService).to have_received(:execute).twice
        expect(result).to have_attributes(success: true, item_count: 3)
        expect(carried).to be_a(Html2rss::FeedResult)
        expect(without_build_date(carried.to_rss.to_s)).to eq(without_build_date(direct.to_rss.to_s))
        expect(without_build_date(carried.to_json_feed.to_s)).to eq(without_build_date(direct.to_json_feed.to_s))
        expect(result.rss).to eq(carried.to_rss.to_s)
      end

      it 'stays off the wire hash and survives a Marshal round trip', :aggregate_failures do
        result = Html2rss.test(config)
        revived = Marshal.load(Marshal.dump(result.feed_result))

        expect(result.to_h).not_to have_key(:feed_result)
        expect(revived.to_rss.to_s).to eq(result.feed_result.to_rss.to_s)
        expect(revived.to_json_feed.to_s).to eq(result.feed_result.to_json_feed.to_s)
      end
    end
  end

  it 'is nil when a gate fails, like rss', :aggregate_failures do
    result = Html2rss.test(configs.fetch('selectors'), min_items: 9)

    expect(result).to have_attributes(success: false, failure_kind: Html2rss::Curation::Test::FailureKind[:min_items],
                                      rss: nil, feed_result: nil)
  end

  it 'is nil when the config fails schema validation or the run raises', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- three failure paths
    schema = Html2rss.test({ channel: { title: 'no url' } })
    allow(Html2rss::RequestService).to receive(:execute).and_raise(Html2rss::RequestService::RequestTimedOut, 'slow')
    raised = Html2rss.test(configs.fetch('selectors'))

    expect(schema).to have_attributes(failure_kind: Html2rss::Curation::Test::FailureKind[:schema], feed_result: nil)
    expect(raised).to have_attributes(failure_kind: Html2rss::Curation::Test::FailureKind[:execution], feed_result: nil)
    expect { Html2rss.feed_result(configs.fetch('selectors')) }.to raise_error(Html2rss::RequestService::RequestTimedOut)
  end
end
