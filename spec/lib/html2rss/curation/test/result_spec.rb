# frozen_string_literal: true

RSpec.describe Html2rss::Curation::Test::Result do
  subject(:result) do
    described_class.new(
      success: true,
      item_count: 5,
      sample_items: [{ title: 'Item 1', url: 'https://example.com/1', published_at: nil }],
      channel_title: 'Example News',
      channel_url: 'https://example.com/news',
      strategy_used: :default,
      duration_seconds: 0.25,
      validation_issues: nil,
      error_message: nil,
      failure_kind: nil,
      rss: '<rss><channel/></rss>'
    )
  end

  let(:failed_fields) do
    { **result.to_h, success: false, rss: nil, validation_issues: nil, error_message: 'slow',
                     failure_kind: Html2rss::Curation::Test::FailureKind[:execution] }
  end

  it 'carries the rss' do
    expect(result.rss).to include('<rss>')
  end

  it 'serializes to hash cleanly' do # rubocop:disable RSpec/ExampleLength
    expect(result.to_h).to include(
      success: true,
      item_count: 5,
      channel_title: 'Example News',
      strategy_used: :default,
      rss: '<rss><channel/></rss>'
    )
  end

  describe '#to_h' do
    it 'serializes every public field and omits response_body', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      issue = Html2rss::Config::ValidationIssue.new(path: %i[channel url], code: :missing_key, message: 'm',
                                                    expected: nil, actual: nil)
      report = Html2rss::Curation::Test::QualityReport.new(warnings: [:x], native_feed: nil,
                                                           metrics: { item_count: 1, dated_count: 1 },
                                                           defer_reason: nil)
      full = described_class.new(
        success: false, item_count: 0, sample_items: [], channel_title: 'T', channel_url: 'https://e.test',
        strategy_used: :default, duration_seconds: 1.5, validation_issues: [issue], error_message: 'bad',
        failure_kind: Html2rss::Curation::Test::FailureKind[:schema], rss: 'rss', quality_report: report,
        enhance_compare: { delta: 1 }, response_body: '<html>'
      )

      expect(full.to_h).to eq(
        success: false, item_count: 0, sample_items: [], items: [], channel_title: 'T', channel_url: 'https://e.test',
        strategy_used: :default, duration_seconds: 1.5, validation_issues: [issue.to_h], error_message: 'bad',
        failure_kind: :schema, rss: 'rss', quality_report: report.to_h, enhance_compare: { delta: 1 }
      )
    end

    it 'includes items in the public hash', :aggregate_failures do
      with_items = described_class.new(**result.to_h, items: [{ title: 'A' }], validation_issues: nil,
                                                      error_message: nil, failure_kind: nil)

      expect(with_items.to_h[:items]).to eq([{ title: 'A' }])
      expect(result.items).to eq([])
    end

    it 'carries the kind of a rescued error, never the error itself', :aggregate_failures do
      wire = described_class.new(**failed_fields, error: Html2rss::RequestService::RequestTimedOut.new('slow')).to_h

      expect(wire).to include(error_kind: :timeout, failure_kind: :execution)
      expect(wire).not_to have_key(:error)
    end

    it 'keeps feed_result in-process, off the wire hash', :aggregate_failures do
      carried = described_class.new(**result.to_h, validation_issues: nil, error_message: nil, failure_kind: nil,
                                                   feed_result: instance_double(Html2rss::FeedResult))

      expect(carried.feed_result).not_to be_nil
      expect(carried.to_h).not_to have_key(:feed_result)
      expect(result.feed_result).to be_nil
    end

    it 'drops nil fields' do
      expect(result.to_h.keys).to eq(%i[success item_count sample_items items channel_title channel_url strategy_used
                                        duration_seconds rss])
    end
  end

  describe '#initialize' do
    it 'defaults the optional fields to nil', :aggregate_failures do
      expect(result).to have_attributes(quality_report: nil, enhance_compare: nil, response_body: nil)
    end
  end
end
