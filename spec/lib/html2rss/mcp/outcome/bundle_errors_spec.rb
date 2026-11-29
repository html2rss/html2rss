# frozen_string_literal: true

RSpec.describe Html2rss::MCP::Outcome::BundleErrors do
  let(:bundle) { Html2rss::Registry::LocalBundle }
  let(:not_configured) { Html2rss::Curation::LocalFeeds::NotConfiguredError.new('unset') }

  describe '.guidance' do
    it 'names the one fix of each bundle error', :aggregate_failures do
      expect(described_class.guidance(bundle::IdCollisionError.new('x'), 'apply'))
        .to eq('Pass a different `id` or `force: true`.')
      expect(described_class.guidance(bundle::UnknownIdError.new('x'), 'remove')).to eq('Call `feeds` to list ids.')
      expect(described_class.guidance(bundle::InvalidIdError.new('x'), 'apply'))
        .to include(Html2rss::Config::Validator::REGISTRY_ID_FORMAT.inspect)
    end

    it 'offers dropping save only on apply', :aggregate_failures do
      expect(described_class.guidance(not_configured,
                                      'apply')).to eq('Set HTML2RSS_REGISTRY_DIR, or retry without `save`.')
      expect(described_class.guidance(not_configured,
                                      'feeds')).to eq('Set HTML2RSS_REGISTRY_DIR to the bundle directory.')
      expect(described_class.guidance(not_configured, nil)).to eq('Set HTML2RSS_REGISTRY_DIR to the bundle directory.')
    end

    it 'has nothing to say about other errors' do
      expect(described_class.guidance(StandardError.new('x'), 'apply')).to be_nil
    end
  end
end
