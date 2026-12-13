# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Registry::BundleRelativePath do
  describe '.validate_config_path!' do
    it 'accepts normal config paths' do
      expect(described_class.validate_config_path!('configs/example.com/feed.yml'))
        .to eq('configs/example.com/feed.yml')
    end

    [
      ['configs/../evil.yml', /Path traversal/],
      ['etc/passwd', /Invalid file path/],
      ['/configs/abs.yml', /Invalid file path/]
    ].each do |path, message|
      it "rejects #{path.inspect}" do
        expect { described_class.validate_config_path!(path) }
          .to raise_error(Html2rss::Registry::InvalidManifest, message)
      end
    end
  end

  describe 'errors' do
    it 'files a rejected path under ConfigError with kind config', :aggregate_failures do
      expect { described_class.validate_config_path!('etc/passwd') }
        .to raise_error(Html2rss::ConfigError) { |error| expect(error.kind).to eq(:config) }
      expect(Html2rss::Registry::PathEscapesBundle.ancestors).to include(Html2rss::ConfigError)
    end
  end

  describe '.resolve_config!' do
    it 'resolves paths under configs/' do
      bundle_dir = '/tmp/example-bundle'
      absolute = described_class.resolve_config!(bundle_dir, 'configs/example.com/news.yml')
      expect(absolute).to eq(File.expand_path('configs/example.com/news.yml', bundle_dir))
    end
  end
end
