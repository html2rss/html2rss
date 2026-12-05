# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'

RSpec.describe Html2rss::Registry::Manifest do
  let(:config_path) { 'configs/example.com/news.yml' }
  let(:dir) { Dir.mktmpdir('registry-manifest-') }
  let(:good_document) do
    { format: 'registry.v1', registry_id: 'r', version: '1', public_key_id: 'k',
      files: { 'configs/a.yml' => 'a' * 64 } }
  end
  let(:manifest) do
    described_class.build(
      file_index: described_class.file_index(dir, [config_path]),
      registry_id: 'test', version: '1.0.0', public_key_id: 'test-key'
    )
  end

  before do
    FileUtils.mkdir_p(File.join(dir, 'configs/example.com'))
    File.write(File.join(dir, config_path), "registry:\n  id: example.com/news\n")
  end

  after { FileUtils.remove_entry(dir) }

  describe '.canonical_bytes_for' do
    it 'deep-sorts keys for deterministic signing bytes' do
      bytes = described_class.canonical_bytes_for(b: 1, a: { z: 2, m: 3 })
      expect(bytes).to eq('{"a":{"m":3,"z":2},"b":1}')
    end

    it 'sorts hashes nested in arrays and leaves scalars alone' do
      bytes = described_class.canonical_bytes_for(list: [{ b: 1, a: 2 }, 3], z: nil)
      expect(bytes).to eq('{"list":[{"a":2,"b":1},3],"z":null}')
    end
  end

  describe '.file_index' do
    it 'maps relative paths to sha256 hex digests', :aggregate_failures do
      index = described_class.file_index(dir, [config_path])
      expect(index.keys).to eq([config_path])
      expect(index.fetch(config_path)).to eq(Digest::SHA256.file(File.join(dir, config_path)).hexdigest)
    end

    it 'returns hex digest strings, not digest objects', :aggregate_failures do
      value = described_class.file_index(dir, [config_path]).fetch(config_path)
      expect(value).to be_a(String)
      expect(value).to match(/\A\h{64}\z/)
    end

    it 'normalizes a leading ./ in the index key' do
      expect(described_class.file_index(dir, ["./#{config_path}"]).keys).to eq([config_path])
    end

    it 'rejects paths outside configs/' do
      expect { described_class.file_index(dir, ['manifest.json']) }
        .to raise_error(Html2rss::Registry::ManifestError, /Invalid file path/)
    end
  end

  describe '.build' do
    let(:build_from) do
      ->(index) { described_class.build(file_index: index, registry_id: 'r', version: '1', public_key_id: 'k') }
    end

    it 'emits registry.v1 metadata and file digests', :aggregate_failures do
      expect([manifest.registry_id, manifest.files.keys]).to eq(['test', [config_path]])
      expect(manifest.canonical_bytes).to eq(described_class.canonical_bytes_for(manifest.to_h))
    end

    it 'normalizes keys and freezes files', :aggregate_failures do
      built = build_from.call("./#{config_path}" => 'a' * 64)
      expect(built.files.keys).to eq([config_path])
      expect(built.files).to be_frozen
      expect([built.version, built.public_key_id]).to eq(%w[1 k])
    end

    it 'rejects keys outside configs/' do
      expect { build_from.call('etc/passwd' => 'a' * 64) }.to raise_error(Html2rss::Registry::ManifestError)
    end

    it 'emits files sorted by path in to_h' do
      built = build_from.call('configs/b.yml' => 'b' * 64, 'configs/a.yml' => 'a' * 64)
      expect(built.to_h.fetch(:files).keys).to eq(%w[configs/a.yml configs/b.yml])
    end

    it 'emits the documented document shape', :aggregate_failures do
      built = build_from.call('configs/a.yml' => 'a' * 64)
      expect(built.to_h.keys).to eq(%i[format registry_id version public_key_id files])
      expect(built.to_h.fetch(:format)).to eq('registry.v1')
      expect(built.to_json).to end_with("}\n")
    end
  end

  describe '.parse' do
    it 'round-trips canonical bytes' do
      expect(described_class.parse(manifest.to_json).canonical_bytes).to eq(manifest.canonical_bytes)
    end

    it 'returns string file keys and a frozen files map', :aggregate_failures do
      parsed = described_class.parse(manifest.to_json)
      expect(parsed.files.keys).to all(be_a(String))
      expect(parsed.files).to be_frozen
    end

    it 'rejects manifest paths that escape configs/' do
      payload = good_document.merge(files: { 'configs/../evil.yml' => 'a' * 64 })

      expect do
        described_class.parse(JSON.generate(payload))
      end.to raise_error(Html2rss::Registry::ManifestError, /Path traversal/)
    end

    {
      'invalid JSON' => ['{', /Invalid manifest JSON/],
      'a wrong format' => [{ format: 'x' }, /Missing format/],
      'a missing format' => [{ format: nil }, /Missing format/],
      'an empty version' => [{ version: '' }, /Missing version/],
      'a missing registry id' => [{ registry_id: nil }, /Missing registry_id/],
      'a missing public key id' => [{ public_key_id: nil }, /Missing public_key_id/],
      'a bad digest' => [{ files: { 'configs/a.yml' => 'zz' } }, /Invalid digest/],
      'a nil digest' => [{ files: { 'configs/a.yml' => nil } }, /Invalid digest/],
      'an uppercase digest' => [{ files: { 'configs/a.yml' => 'A' * 64 } }, /Invalid digest/],
      'a padded digest' => [{ files: { 'configs/a.yml' => "#{'a' * 64}\n" } }, /Invalid digest/],
      'no files' => [{ files: {} }, /Missing files/],
      'a null files map' => [{ files: nil }, /Missing files/],
      'a list of files' => [{ files: ['configs/a.yml'] }, /Missing files/]
    }.each do |name, (override, message)|
      it "rejects #{name}" do
        json = override.is_a?(Hash) ? JSON.generate(good_document.merge(override)) : override
        expect { described_class.parse(json) }.to raise_error(Html2rss::Registry::ManifestError, message)
      end
    end

    %i[format files registry_id version public_key_id].each do |key|
      it "rejects a document without the #{key} key at all" do
        expect { described_class.parse(JSON.generate(good_document.except(key))) }
          .to raise_error(Html2rss::Registry::ManifestError)
      end
    end

    it 'names the parser error and the offending path in messages', :aggregate_failures do
      expect { described_class.parse('{') }.to raise_error(Html2rss::Registry::ManifestError, /JSON: .*\S/)
      expect { described_class.parse(JSON.generate(good_document.merge(files: { 'configs/z.yml' => 'x' }))) }
        .to raise_error(Html2rss::Registry::ManifestError, %r{Invalid digest for configs/z.yml})
    end
  end

  describe '.normalize_version' do
    it 'strips leading v' do
      expect(described_class.normalize_version('v2026.08.23')).to eq('2026.08.23')
    end

    it 'stringifies non-string versions', :aggregate_failures do
      expect(described_class.normalize_version(nil)).to eq('')
      expect(described_class.normalize_version(12)).to eq('12')
    end
  end

  describe '.compare_versions' do
    it 'compares semantic/calendar versions numerically', :aggregate_failures do
      expect(described_class.compare_versions('v2026.08.22', '2026.08.21')).to eq(1)
      expect(described_class.compare_versions('2026.08.21', '2026.08.22')).to eq(-1)
      expect(described_class.compare_versions('1.0.0', '1.0.0')).to eq(0)
    end

    it 'compares numerically rather than lexically and falls back to strings', :aggregate_failures do
      expect(described_class.compare_versions('1.10.0', '1.9.0')).to eq(1)
      expect(described_class.compare_versions('v1.9', '1.10')).to eq(-1)
      expect(described_class.compare_versions('not a version', 'not b version')).to eq(-1)
      expect(described_class.compare_versions('vx y', 'x y')).to eq(0)
      expect(described_class.compare_versions('abc', '1.0')).to eq(1)
    end
  end

  describe '.exceeds_max?' do
    [
      ['2026.08.22', '2026.08.21', true],
      ['2026.08.21', '2026.08.22', false],
      ['v2026.08.22', '2026.08.21', true],
      ['2026.08.22', nil, false],
      ['1.0.0', '', false],
      ['1.0.0', '1.0.0', false]
    ].each do |manifest_version, max_version, expected|
      it "returns #{expected} for #{manifest_version} vs #{max_version.inspect}" do
        expect(described_class.exceeds_max?(manifest_version, max_version)).to be(expected)
      end
    end
  end
end
