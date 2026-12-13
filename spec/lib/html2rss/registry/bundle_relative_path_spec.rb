# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Registry::BundleRelativePath do
  describe '.validate_config_path!' do
    it 'accepts normal config paths' do
      expect(described_class.validate_config_path!('configs/example.com/feed.yml'))
        .to eq('configs/example.com/feed.yml')
    end

    it 'strips one leading ./ and accepts symbols', :aggregate_failures do
      expect(described_class.validate_config_path!('./configs/a.yml')).to eq('configs/a.yml')
      expect(described_class.validate_config_path!(:'configs/a.yml')).to eq('configs/a.yml')
    end

    [
      ['configs/../evil.yml', %r{Path traversal in "configs/\.\./evil.yml"}],
      ['configs/a/..', /Path traversal/],
      ['etc/passwd', %r{Invalid file path "etc/passwd"}],
      ['/configs/abs.yml', /Invalid file path/],
      ['configs', /Invalid file path/],
      ['./etc/passwd', %r{Invalid file path "\./etc/passwd"}],
      ['configs/', %r{Invalid file path "configs/"}],
      ['configs/.', /Path traversal/],
      ['configs/./a.yml', /Path traversal/],
      ['configs//a.yml', /Invalid file path/],
      ['configs/a/', /Invalid file path/]
    ].each do |path, message|
      it "rejects #{path.inspect}" do
        expect { described_class.validate_config_path!(path) }
          .to raise_error(Html2rss::Registry::InvalidManifest, message)
      end
    end

    it 'rejects traversal however deep it hides' do
      deep = "configs/#{'a/' * 300}../x.yml"
      expect do
        described_class.validate_config_path!(deep)
      end.to raise_error(Html2rss::Registry::InvalidManifest, /traversal/)
    end

    it 'files a rejected path under ConfigError with kind config', :aggregate_failures do
      expect { described_class.validate_config_path!('etc/passwd') }
        .to raise_error(Html2rss::ConfigError) { |error| expect(error.kind).to eq(:config) }
    end
  end

  describe '.resolve_config!' do
    it 'resolves paths under configs/' do
      absolute = described_class.resolve_config!('/tmp/example-bundle', 'configs/example.com/news.yml')
      expect(absolute).to eq('/tmp/example-bundle/configs/example.com/news.yml')
    end

    it 'rejects paths outside configs/' do
      expect { described_class.resolve_config!('/tmp/example-bundle', 'configs/') }
        .to raise_error(Html2rss::Registry::InvalidManifest)
    end
  end
end
