# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe Html2rss::Registry::Signer do
  describe '.sign!' do
    it 'writes an Ed25519 signature for a manifest' do
      manifest = build_fixture_manifest

      Dir.mktmpdir do |bundle_dir|
        path = described_class.sign!(manifest, key_pem: test_private_key_pem, bundle_dir:)
        expect(File.read(path)).not_to be_empty
      end
    end

    it 'rejects non-Ed25519 signing keys' do
      manifest = build_fixture_manifest
      rsa_pem = OpenSSL::PKey::RSA.generate(2048).to_pem

      expect do
        described_class.sign!(manifest, key_pem: rsa_pem, signature_path: '/tmp/manifest.sig')
      end.to raise_error(Html2rss::Registry::SigningError, /Ed25519/)
    end

    it 'writes manifest.sig into bundle_dir and returns that path', :aggregate_failures do
      Dir.mktmpdir do |bundle_dir|
        path = described_class.sign!(build_fixture_manifest, key_pem: test_private_key_pem, bundle_dir:)

        expect(path).to eq(File.join(bundle_dir, 'manifest.sig'))
        expect(File.file?(path)).to be(true)
      end
    end

    it 'writes a signature that verifies against the public key' do
      manifest = build_fixture_manifest
      Dir.mktmpdir do |dir|
        path = described_class.sign!(manifest, key_pem: test_private_key_pem, signature_path: File.join(dir, 'x.sig'))

        expect(test_public_key.verify(nil, File.read(path).unpack1('m0'), manifest.canonical_bytes)).to be(true)
      end
    end

    it 'prefers an explicit signature_path over bundle_dir' do
      Dir.mktmpdir do |dir|
        keys = { key_pem: test_private_key_pem, bundle_dir: dir, signature_path: File.join(dir, 'custom.sig') }
        described_class.sign!(build_fixture_manifest, **keys)

        expect(Dir.children(dir)).to eq(['custom.sig'])
      end
    end

    it 'requires bundle_dir or signature_path' do
      expect { described_class.sign!(build_fixture_manifest, key_pem: test_private_key_pem) }
        .to raise_error(Html2rss::Registry::SigningError, 'bundle_dir or signature_path is required')
    end

    it 'names the Ed25519 requirement exactly' do
      rsa_pem = OpenSSL::PKey::RSA.generate(2048).to_pem

      expect { described_class.sign!(build_fixture_manifest, key_pem: rsa_pem, signature_path: '/nonexistent/x.sig') }
        .to raise_error(Html2rss::Registry::SigningError, 'Signing key must be Ed25519')
    end
  end
end
