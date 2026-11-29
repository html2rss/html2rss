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

  let(:base) do
    { registry: { id: 'example.com/x' }, directory: { title: 'T' }, channel: { url: 'https://example.com/x' } }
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

    it 'sorts by id rather than by path and reports the failing path', :aggregate_failures do
      described = described_class.entries_from_configs('b.yml' => news_config, 'a.yml' => section_config)
      broken = { 'configs/z.yml' => news_config.merge(directory: {}) }

      expect(described.map(&:id)).to eq(%w[example.com/news example.org/section_sub])
      expect { described_class.entries_from_configs(broken) }
        .to raise_error(described_class::MissingDirectoryTitle, 'Missing directory.title in configs/z.yml')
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

    it 'requires directory.title with the path in the message' do
      config = base.merge(directory: { title: '  ' })

      expect { described_class.assemble_entry('configs/example.com/x.yml', config) }
        .to raise_error(described_class::MissingDirectoryTitle, 'Missing directory.title in configs/example.com/x.yml')
    end

    it 'omits absent optional fields and defaults topics', :aggregate_failures do
      entry = described_class.assemble_entry('p', base)

      expect(entry.directory).to eq(title: 'T', topics: [])
      expect(entry.channel).to eq(url: 'https://example.com/x', title: 'T')
    end

    it 'carries summary, topics, language and channel title', :aggregate_failures do
      config = base.merge(directory: { title: 'T', summary: 'S', topics: %w[a b] },
                          channel: { url: 'https://example.com/x', language: 'en', title: 'C' })
      entry = described_class.assemble_entry('p', config)

      expect(entry.directory).to eq(title: 'T', summary: 'S', topics: %w[a b])
      expect(entry.channel).to eq(url: 'https://example.com/x', language: 'en', title: 'C')
    end

    it 'derives parameter types from channel url tokens' do
      url_with_tokens = ['https://example.com/%<page>d/%', '{slug}/%<name>s/%<n>i/%<u>u/%<f>f'].join
      schema = described_class.assemble_entry('p', base.merge(channel: { url: url_with_tokens })).parameters[:schema]

      expect(schema.transform_values { |type| type['type'] }).to eq(
        'page' => 'integer', 'slug' => 'string', 'name' => 'string', 'n' => 'integer', 'u' => 'integer', 'f' => 'string'
      )
    end

    it 'lets declared parameter types win and ignores malformed blocks', :aggregate_failures do
      config = base.merge(channel: { url: 'https://example.com/%<page>s' },
                          parameters: { page: { type: 'integer', default: 1, extra: 1 }, bad: 'x', nodefault: {} })
      parameters = described_class.assemble_entry('p', config).parameters

      expect(parameters[:schema]).to eq('page' => { 'type' => 'integer' }, 'nodefault' => {})
      expect(parameters[:defaults]).to eq('page' => 1)
    end

    it 'requires a directory block and keeps nil defaults', :aggregate_failures do
      expect { described_class.assemble_entry('p', base.except(:directory)) }
        .to raise_error(described_class::MissingDirectoryTitle)
      config = base.merge(parameters: { page: { default: nil } })
      expect(described_class.assemble_entry('p', config).parameters[:defaults]).to eq('page' => nil)
    end

    it 'stringifies a non-string title and names the path for a missing id', :aggregate_failures do
      entry = described_class.assemble_entry('p', base.merge(directory: { title: 5 }))

      expect(entry.directory[:title]).to eq('5')
      expect(entry.channel[:title]).to eq('5')
      expect { described_class.assemble_entry('configs/q.yml', base.merge(registry: {})) }
        .to raise_error(described_class::MissingRegistryId, 'Missing registry.id in configs/q.yml')
    end

    it 'treats non-hash parameters as none' do
      parameters = described_class.assemble_entry('p', base.merge(parameters: 'x')).parameters

      expect(parameters).to eq(schema: {}, defaults: {})
    end
  end

  describe '.entry_id' do
    it 'requires registry.id' do
      expect do
        described_class.entry_id({ channel: { url: 'https://example.com' } }, 'configs/example.com/x.yml')
      end.to raise_error(described_class::MissingRegistryId, /Missing registry.id/)
    end

    it 'names the path when registry.id is blank' do
      expect { described_class.entry_id({ registry: { id: ' ' } }, 'configs/p.yml') }
        .to raise_error(described_class::MissingRegistryId, 'Missing registry.id in configs/p.yml')
    end

    it 'returns the id as a string and tolerates a missing path', :aggregate_failures do
      expect(described_class.entry_id({ registry: { id: 7 } })).to eq('7')
      expect do
        described_class.entry_id({})
      end.to raise_error(described_class::MissingRegistryId, 'Missing registry.id in ')
    end
  end
end
