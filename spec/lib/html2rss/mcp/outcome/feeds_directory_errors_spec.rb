# frozen_string_literal: true

RSpec.describe Html2rss::MCP::Outcome::FeedsDirectoryErrors do
  let(:errors) { Html2rss::FeedsDirectory }
  let(:not_configured) { Html2rss::Curation::LocalFeeds::NotConfigured.new('unset') }

  describe '.guidance' do
    it 'names the one fix of each feeds directory error', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one fix per error
      expect(described_class.guidance(errors::IdCollision.new('x'), 'apply'))
        .to eq('Pass a different `id` or `force: true`.')
      expect(described_class.guidance(errors::UnknownId.new('x'),
                                      'remove')).to eq('Call `feeds` for the saved ids, then retry `remove`.')
      expect(described_class.guidance(errors::InvalidId.new('x'), 'apply'))
        .to eq('Pass an `id` that fits the format the error message states.')
    end

    it 'offers dropping save only on apply', :aggregate_failures do
      expect(described_class.guidance(not_configured,
                                      'apply')).to eq('Set HTML2RSS_FEEDS_DIR, or retry without `save`.')
      expect(described_class.guidance(not_configured,
                                      'feeds')).to eq('Set HTML2RSS_FEEDS_DIR to the feeds directory.')
      expect(described_class.guidance(not_configured, nil)).to eq('Set HTML2RSS_FEEDS_DIR to the feeds directory.')
    end

    it 'has nothing to say about other errors' do
      expect(described_class.guidance(StandardError.new('x'), 'apply')).to be_nil
    end
  end
end
