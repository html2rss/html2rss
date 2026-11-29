# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Registry::CatalogBuilder do
  let(:news_config) do
    {
      registry: { id: 'example.com/news' },
      directory: { title: 'Example — News', topics: ['ai'] },
      channel: { url: 'https://www.example.com/news' },
      selectors: { items: { selector: 'li' } }
    }
  end

  let(:section_config) do
    {
      registry: { id: 'example.org/section_sub' },
      directory: { title: 'Example Section', topics: ['tech'] },
      channel: { url: 'https://www.example.org/%<section>s/' },
      parameters: { section: { type: 'string', default: 'tech' } },
      selectors: { items: { selector: 'li' } }
    }
  end

  describe '.entries_from_configs' do
    subject(:entries) do
      described_class.entries_from_configs(
        'configs/example.com/news.yml' => news_config,
        'configs/example.org/section_sub.yml' => section_config
      )
    end

    it 'returns sorted catalog entries', :aggregate_failures do
      expect(entries.map(&:id)).to eq(%w[example.com/news example.org/section_sub])
      expect(entries).to all(be_a(Html2rss::Registry::CatalogEntry))
    end

    it 'ignores configs not present in the path map' do
      expect(entries.map(&:id)).not_to include('example.com/extra')
    end

    context 'with example.com/news' do
      subject(:entry) { entries.find { |candidate| candidate.id == 'example.com/news' } }

      it 'maps news identifiers from registry.id' do
        expect(entry).to have_attributes(
          id: 'example.com/news',
          path: '/example.com/news.rss'
        )
      end

      it 'maps news titles and parameters', :aggregate_failures do
        expect(entry.directory[:title]).to eq('Example — News')
        expect(entry.channel[:title]).to eq('Example — News')
        expect(entry.parameters).to eq(schema: {}, defaults: {})
      end
    end
  end

  describe '.assemble_entry' do
    it 'maps parameterized configs to schema and defaults', :aggregate_failures do
      entry = described_class.assemble_entry('configs/example.org/section_sub.yml', section_config)

      expect(entry.id).to eq('example.org/section_sub')
      expect(entry.parameters[:defaults]).to eq('section' => 'tech')
      expect(entry.parameters[:schema]['section']).to eq('type' => 'string')
      expect(entry.to_h.keys).to contain_exactly(:id, :path, :directory, :channel, :parameters)
    end
  end

  describe '.entry_id' do
    it 'requires registry.id' do
      expect do
        described_class.entry_id({ channel: { url: 'https://example.com' } }, 'configs/example.com/x.yml')
      end.to raise_error(described_class::MissingRegistryId, /Missing registry.id/)
    end
  end
end
