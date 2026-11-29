# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'

RSpec.describe Html2rss::Registry::Manifest do
  let(:config_path) { 'configs/example.com/news.yml' }

  def with_bundle_dir
    Dir.mktmpdir('registry-manifest-') do |dir|
      FileUtils.mkdir_p(File.join(dir, 'configs/example.com'))
      File.write(File.join(dir, config_path), "registry:\n  id: example.com/news\n")
      yield dir
    end
  end

  def build_manifest(dir)
    described_class.build(
      file_index: described_class.file_index(dir, [config_path]),
      registry_id: 'test', version: '1.0.0', public_key_id: 'test-key'
    )
  end

  describe '.canonical_bytes_for' do
    it 'deep-sorts keys for deterministic signing bytes' do
      bytes = described_class.canonical_bytes_for(b: 1, a: { z: 2, m: 3 })
      expect(bytes).to eq('{"a":{"m":3,"z":2},"b":1}')
    end
  end

  describe '.file_index' do
    it 'maps relative paths to sha256 hex digests', :aggregate_failures do
      with_bundle_dir do |dir|
        index = described_class.file_index(dir, [config_path])
        expect(index.keys).to eq([config_path])
        expect(index.fetch(config_path)).to eq(Digest::SHA256.file(File.join(dir, config_path)).hexdigest)
      end
    end

    it 'rejects paths outside configs/' do
      with_bundle_dir do |dir|
        expect { described_class.file_index(dir, ['manifest.json']) }
          .to raise_error(Html2rss::Registry::ManifestError, /Invalid file path/)
      end
    end
  end

  describe '.build' do
    it 'emits registry.v1 metadata and file digests', :aggregate_failures do
      with_bundle_dir do |dir|
        manifest = build_manifest(dir)
        expect([manifest.registry_id, manifest.files.keys]).to eq(['test', [config_path]])
        expect(manifest.canonical_bytes).to eq(described_class.canonical_bytes_for(manifest.to_h))
      end
    end
  end

  describe '.parse' do
    it 'round-trips canonical bytes' do
      with_bundle_dir do |dir|
        manifest = build_manifest(dir)
        expect(described_class.parse(manifest.to_json).canonical_bytes).to eq(manifest.canonical_bytes)
      end
    end

    it 'rejects manifest paths that escape configs/' do
      payload = { format: 'registry.v1', registry_id: 'test', version: '1.0.0', public_key_id: 'k',
                  files: { 'configs/../evil.yml' => 'a' * 64 } }

      expect do
        described_class.parse(JSON.generate(payload))
      end.to raise_error(Html2rss::Registry::ManifestError, /Path traversal/)
    end

    {
      'invalid JSON' => ['{', /Invalid manifest JSON/],
      'a wrong format' => [{ format: 'x' }, /Missing format/],
      'an empty version' => [{ version: '' }, /Missing version/],
      'a bad digest' => [{ files: { 'configs/a.yml' => 'zz' } }, /Invalid digest/],
      'no files' => [{ files: {} }, /Missing files/]
    }.each do |name, (override, message)|
      it "rejects #{name}" do
        good = { format: 'registry.v1', registry_id: 'r', version: '1', public_key_id: 'k',
                 files: { 'configs/a.yml' => 'a' * 64 } }
        json = override.is_a?(Hash) ? JSON.generate(good.merge(override)) : override
        expect { described_class.parse(json) }.to raise_error(Html2rss::Registry::ManifestError, message)
      end
    end
  end

  describe '.normalize_version' do
    it 'strips leading v' do
      expect(described_class.normalize_version('v2026.08.23')).to eq('2026.08.23')
    end
  end

  describe '.compare_versions' do
    it 'compares semantic/calendar versions numerically', :aggregate_failures do
      expect(described_class.compare_versions('v2026.08.22', '2026.08.21')).to eq(1)
      expect(described_class.compare_versions('2026.08.21', '2026.08.22')).to eq(-1)
      expect(described_class.compare_versions('1.0.0', '1.0.0')).to eq(0)
    end
  end

  describe '.exceeds_max?' do
    [
      ['2026.08.22', '2026.08.21', true],
      ['2026.08.21', '2026.08.22', false],
      ['v2026.08.22', '2026.08.21', true],
      ['2026.08.22', nil, false]
    ].each do |manifest_version, max_version, expected|
      it "returns #{expected} for #{manifest_version} vs #{max_version.inspect}" do
        expect(described_class.exceeds_max?(manifest_version, max_version)).to be(expected)
      end
    end
  end
end
