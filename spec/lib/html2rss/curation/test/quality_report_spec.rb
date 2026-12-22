# frozen_string_literal: true

RSpec.describe Html2rss::Curation::Test::QualityReport do
  let(:audit) do
    Html2rss::Curation::Test::Quality::Audit.new(warnings: [:duplicate_urls], metrics: { item_count: 2 })
  end

  describe '.from_audit' do
    it 'copies audit warnings and metrics without a native feed', :aggregate_failures do
      report = described_class.from_audit(audit)

      expect(report).to have_attributes(warnings: [:duplicate_urls], metrics: { item_count: 2 }, native_feed: nil,
                                        defer_reason: nil)
      expect(report.warnings).to be_frozen
    end

    it 'flags a discovered native feed and defers to it', :aggregate_failures do
      report = described_class.from_audit(audit, native_feed: 'https://e.test/feed')

      expect(report).to have_attributes(warnings: %i[duplicate_urls native_feed_present],
                                        native_feed: 'https://e.test/feed', defer_reason: :native_feed)
      expect(audit.warnings).to eq([:duplicate_urls])
    end

    it 'does not duplicate an existing native_feed_present warning' do
      existing = audit.with(warnings: [:native_feed_present])

      expect(described_class.from_audit(existing, native_feed: 'https://e.test/feed').warnings)
        .to eq([:native_feed_present])
    end
  end

  describe '#amend' do
    let(:report) { described_class.from_audit(audit) }

    it 'appends each warning once and merges metrics', :aggregate_failures do
      amended = report.amend(%i[url_mismatch url_mismatch], { url_mismatch: true })

      expect(amended).to have_attributes(warnings: %i[duplicate_urls url_mismatch],
                                         metrics: { item_count: 2, url_mismatch: true })
      expect(amended.warnings).to be_frozen
    end

    it 'merges suggestions over the current ones, keeping the original untouched', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one merge sequence
      fix = { patch: {}, summary: 'Use h2.' }
      once = report.amend([], {}, added_suggestions: { short_titles: [fix] })

      expect(once.amend([], {}, added_suggestions: { dropped_without_url: [fix] }).suggestions)
        .to eq(short_titles: [fix], dropped_without_url: [fix])
      expect(report.suggestions).to eq({})
      expect(report.amend([], {}).suggestions).to eq({})
    end

    it 'leaves the original untouched' do
      report.amend([:url_mismatch], { url_mismatch: true })

      expect(report).to have_attributes(warnings: [:duplicate_urls], metrics: { item_count: 2 })
    end
  end

  describe '#failure_reasons' do
    it 'reads the strict-quality thresholds from the metrics' do
      report = quality_report_with(item_count: 2, unique_url_count: 1, short_title_count: 1)

      expect(report.failure_reasons).to eq(%i[duplicate_urls short_titles])
    end
  end

  describe '#dropped_without_url?' do
    it 'is true only when selector matches were dropped for having no URL', :aggregate_failures do
      expect(quality_report_with(dropped_without_url: 2).dropped_without_url?).to be(true)
      expect(quality_report_with.dropped_without_url?).to be(false)
    end
  end

  describe '#mostly_dropped_without_url?' do
    it 'is true only when drops outnumber the rendered items', :aggregate_failures do
      expect(quality_report_with(item_count: 2, dropped_without_url: 3).mostly_dropped_without_url?).to be(true)
      expect(quality_report_with(item_count: 2, dropped_without_url: 2).mostly_dropped_without_url?).to be(false)
      expect(quality_report_with(item_count: 2).mostly_dropped_without_url?).to be(false)
    end
  end

  describe '#emptied_by_exclusion?' do
    it 'is true only when exclusions dropped items and none is left', :aggregate_failures do
      expect(quality_report_with(item_count: 0, excluded_items: 2).emptied_by_exclusion?).to be(true)
      expect(quality_report_with(item_count: 1, excluded_items: 2).emptied_by_exclusion?).to be(false)
      expect(quality_report_with(item_count: 0).emptied_by_exclusion?).to be(false)
      expect(quality_report_with(excluded_items: 2).emptied_by_exclusion?).to be(false)
    end
  end

  describe '#to_h' do
    it 'stringifies warnings and omits native feed keys when absent' do
      expect(described_class.from_audit(audit).to_h).to eq(warnings: ['duplicate_urls'], metrics: { item_count: 2 })
    end

    it 'includes native feed and stringified defer reason when present' do
      expect(described_class.from_audit(audit, native_feed: 'https://e.test/feed').to_h).to eq(
        warnings: %w[duplicate_urls native_feed_present], metrics: { item_count: 2 },
        native_feed: 'https://e.test/feed', defer_reason: 'native_feed'
      )
    end

    it 'merges page-evidenced suggestions beside the enhance ones', :aggregate_failures do
      fix = { patch: { selectors: { title: { selector: 'h2' } } }, summary: 'Use h2.' }
      report = described_class.from_audit(audit).amend(%i[enhance_no_op short_titles],
                                                       { enhance_gains: { keys_added: { title: 0, url: 0 } } },
                                                       added_suggestions: { short_titles: [fix] })

      expect(report.to_h.fetch(:suggestions)).to match(enhance_no_op: [a_hash_including(:patch)], short_titles: [fix])
    end

    it 'keys the enhance-off suggestion by the enhance warnings it fixes' do
      report = described_class.from_audit(audit).amend(%i[enhance_no_op],
                                                       { enhance_gains: { keys_added: { title: 0, url: 0 } } })
      fix = { patch: { selectors: { items: { enhance: false } } }, summary: a_string_starting_with('Turn off enhance') }

      expect(report.to_h).to include(warnings: %w[duplicate_urls enhance_no_op], suggestions: { enhance_no_op: [fix] })
    end
  end

  describe 'rating' do
    it 'is absent from the wire and nil for a hand-built report without a rating', :aggregate_failures do
      report = described_class.from_audit(audit)

      expect(report.rating).to be_nil
      expect(report.to_h).not_to include(:rating, :rating_reasons)
    end

    it 'is ok when rated with no reasons', :aggregate_failures do
      wire = described_class.from_audit(audit, rating_reasons: []).to_h

      expect(wire).to include(rating: 'ok', rating_reasons: [])
    end

    it 'is poor with its reason codes, kept through amend', :aggregate_failures do
      report = described_class.from_audit(audit, rating_reasons: %i[sparse undated_short_titles]).amend([], { x: 1 })

      expect(report.to_h).to include(rating: 'poor', rating_reasons: %w[sparse undated_short_titles])
    end
  end
end
