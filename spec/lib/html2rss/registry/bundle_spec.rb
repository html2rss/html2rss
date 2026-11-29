# frozen_string_literal: true

require 'spec_helper'
require 'yaml'

RSpec.describe Html2rss::Registry::Bundle do
  describe '.load' do
    include_context 'with copied valid bundle'

    let(:bundle) { described_class.load(bundle_dir, trust: :signed, public_keys:) }
    let(:conflict) { Html2rss::Registry::InvalidConfig }

    it 'loads verified configs and catalog entries', :aggregate_failures do
      expect(bundle.manifest.registry_id).to eq('test')
      expect(bundle.configs.keys).to include('example.com/news', 'example.org/section_sub')
      expect(bundle.catalog_entries.map(&:id)).to eq(bundle.catalog_entries.map(&:id).sort)
    end

    it 'reads each config YAML file once' do
      allow(YAML).to receive(:safe_load_file).and_call_original
      bundle
      expect(YAML).to have_received(:safe_load_file).with(a_string_starting_with(bundle_dir), symbolize_names: true)
                                                    .exactly(bundled_config_paths(bundle_dir).size).times
    end

    it 'rejects duplicate registry.id values' do
      duplicate_news_config!(bundle_dir)

      expect { bundle }.to raise_error(conflict, %r{Duplicate or conflicting registry.id: example.com/news})
    end

    it 'indexes registry.aliases into configs without duplicating catalog entries', :aggregate_failures do
      alias_news_config!(bundle_dir, ['example.com/press', 'example.com/legacy-news'])

      expect(bundle.configs['example.com/press']).to be(bundle.configs['example.com/news'])
      expect(bundle.configs['example.com/legacy-news']).to be(bundle.configs['example.com/news'])
      expect(bundle.catalog_entries.map(&:id)).not_to include('example.com/press', 'example.com/legacy-news')
    end

    it 'rejects conflicting aliases' do
      alias_news_config!(bundle_dir, ['example.org/section_sub'])

      expect { bundle }.to raise_error(
        conflict, %r{Duplicate or conflicting (?:alias|registry\.id): example\.org/section_sub}
      )
    end

    it 'validates every bundled config' do
      with_invalid_bundle do |invalid_dir|
        expect { described_class.load(invalid_dir, trust: :integrity_only, public_keys:) }
          .to raise_error(conflict, %r{\AInvalid config configs/example.com/bad.yml: channel\.\w+ .+; channel\.\w+ .+})
      end
    end

    it 'rejects configs that are not a mapping', :aggregate_failures do
      ['', "- a\n- b\n"].each do |body|
        File.write(File.join(bundle_dir, 'configs/example.com/news.yml'), body)
        write_manifest!(bundle_dir, build_fixture_manifest(bundle_dir:))

        expect { bundle }.to raise_error(conflict, 'Invalid config configs/example.com/news.yml: expected a mapping')
      end
    end

    it 'names the alias when an alias collides with an alias' do
      alias_news_config!(bundle_dir, %w[dup dup])

      expect { bundle }.to raise_error(conflict, 'Duplicate or conflicting alias: dup')
    end

    it 'keys configs by registry id mapped to the loaded hash', :aggregate_failures do
      expect(bundle.configs['example.org/section_sub']).to include(registry: { id: 'example.org/section_sub' })
      expect(bundle.configs.fetch('example.com/news').dig(:channel, :url)).to eq('https://www.example.com/news')
    end
  end
end
