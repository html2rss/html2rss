# frozen_string_literal: true

require 'climate_control'
require 'tmpdir'

RSpec.describe Html2rss::Curation::LocalFeeds do
  let(:config) do
    { channel: { url: 'https://example.com/news' }, strategy: :default,
      selectors: { items: { selector: 'article', enhance: false }, title: { selector: 'h1' },
                   url: { selector: 'a', extractor: 'href' } } }
  end

  describe '.configured?' do
    it 'ignores an unset or blank value', :aggregate_failures do
      ClimateControl.modify(HTML2RSS_REGISTRY_DIR: nil) { expect(described_class).not_to be_configured }
      ClimateControl.modify(HTML2RSS_REGISTRY_DIR: '  ') { expect(described_class).not_to be_configured }
      ClimateControl.modify(HTML2RSS_REGISTRY_DIR: ' x ') { expect(described_class).to be_configured }
      ClimateControl.modify(HTML2RSS_REGISTRY_DIR: "\t\n") { expect(described_class).not_to be_configured }
    end
  end

  describe '.feeds_directory' do
    it 'fails with guidance when the directory is unset', :aggregate_failures do
      ClimateControl.modify(HTML2RSS_REGISTRY_DIR: nil) do
        expect do
          described_class.feeds_directory
        end.to raise_error(described_class::NotConfiguredError, /HTML2RSS_REGISTRY_DIR/)
      end
    end

    it 'is an environment error, not a caller option' do
      expect(described_class::NotConfiguredError.ancestors).not_to include(Html2rss::InvalidOption)
    end

    it 'builds the feeds directory in the trimmed configured directory' do
      Dir.mktmpdir do |dir|
        ClimateControl.modify(HTML2RSS_REGISTRY_DIR: " #{dir} ") do
          described_class.feeds_directory.save(config, id: 'blog')
        end

        expect(File.file?(File.join(dir, 'configs/blog.yml'))).to be(true)
      end
    end
  end
end
