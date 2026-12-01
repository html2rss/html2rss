# frozen_string_literal: true

RSpec.describe Html2rss::Registry::LocalBundle::Entry do
  describe '#to_h' do
    it 'is the wire shape with an ISO 8601 UTC saved_at' do
      entry = described_class.new(id: 'a', url: 'https://example.com', title: 'T',
                                  saved_at: Time.new(2026, 1, 2, 4, 4, 5, '+01:00'), digest: 'd')

      expect(entry.to_h).to eq(id: 'a', url: 'https://example.com', title: 'T', saved_at: '2026-01-02T03:04:05Z',
                               digest: 'd')
    end

    it 'leaves saved_at nil for a listed file that is gone' do
      entry = described_class.new(id: 'a', url: nil, title: nil, saved_at: nil, digest: 'd')

      expect(entry.to_h).to include(saved_at: nil)
    end
  end
end
