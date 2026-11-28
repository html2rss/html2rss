# frozen_string_literal: true

RSpec.describe Html2rss::Curation::Test::FailureKind do
  describe '.[]' do
    it 'rejects unknown names with the offending name' do
      expect { described_class[:timeout] }.to raise_error(Html2rss::InvalidOption, 'unknown failure kind: :timeout')
    end

    it 'returns the same instance for symbol and string names', :aggregate_failures do
      expect(described_class[:schema]).to be(described_class['schema'])
      expect { described_class.new(name: :schema) }.to raise_error(NoMethodError)
    end
  end

  describe '#schema?' do
    it 'is true only for the schema kind' do
      expect(%i[schema execution min_items quality].select { described_class[_1].schema? }).to eq([:schema])
    end
  end

  describe '#to_sym' do
    it 'returns the name symbol' do
      expect(described_class['min_items'].to_sym).to be(:min_items)
    end
  end

  describe '#to_s' do
    it 'returns the name string' do
      expect(described_class[:quality].to_s).to eq('quality')
    end
  end
end
