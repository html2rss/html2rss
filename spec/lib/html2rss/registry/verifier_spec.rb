# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Registry::Verifier do
  describe '.verify!' do
    include_context 'with copied valid bundle'

    let(:failure) { Html2rss::Registry::VerificationError }
    let(:signature_file) { File.join(bundle_dir, Html2rss::Registry::Manifest::SIGNATURE_FILE) }
    let(:signed) { ->(keys = public_keys) { described_class.verify!(bundle_dir, trust: :signed, public_keys: keys) } }

    it 'accepts a signed bundle with the pinned public key' do
      expect(signed.call.registry_id).to eq('test')
    end

    it 'rejects unknown public_key_id for signed trust' do
      expect { signed.call({}) }.to raise_error(failure, /Unknown public_key_id: test-key/)
    end

    it 'rejects missing manifest signature for signed trust' do
      File.delete(signature_file)

      expect { signed.call }.to raise_error(failure, /Missing manifest.sig/)
    end

    it 'accepts integrity-only verification without a signature' do
      File.delete(signature_file)

      expect(described_class.verify!(bundle_dir, trust: :integrity_only, public_keys:).version).to eq('1.0.0')
    end

    it 'rejects tampered config files' do
      config_path = File.join(bundle_dir, 'configs/example.com/news.yml')
      File.write(config_path, "#{File.read(config_path)}\n")

      expect { described_class.verify!(bundle_dir, trust: :integrity_only, public_keys:) }
        .to raise_error(failure, /Digest mismatch/)
    end

    it 'rejects invalid signatures' do
      File.write(signature_file, ['bad'].pack('m0'))

      expect { signed.call }.to raise_error(failure, /Invalid manifest signature/)
    end

    it 'rejects non-Ed25519 public keys' do
      rsa_keys = { RegistryTestSupport::TEST_KEY_ID => OpenSSL::PKey::RSA.generate(2048) }

      expect { signed.call(rsa_keys) }.to raise_error(failure, /Public key must be Ed25519/)
    end

    it 'rejects a bundle without manifest.json' do
      File.delete(File.join(bundle_dir, Html2rss::Registry::Manifest::MANIFEST_FILE))

      expect { signed.call }.to raise_error(failure, 'Missing manifest.json')
    end

    it 'rejects unknown trust modes' do
      expect { described_class.verify!(bundle_dir, trust: :none, public_keys:) }
        .to raise_error(failure, 'Unknown trust mode: :none')
    end

    it 'rejects files listed in the manifest but absent on disk' do
      File.delete(File.join(bundle_dir, 'configs/example.org/section_sub.yml'))

      expect { signed.call }.to raise_error(failure, 'Missing file configs/example.org/section_sub.yml')
    end

    it 'names the file with a digest mismatch' do
      File.write(File.join(bundle_dir, 'configs/example.com/news.yml'), 'changed')

      expect { signed.call }.to raise_error(failure, 'Digest mismatch for configs/example.com/news.yml')
    end

    it 'rejects malformed signature encoding' do
      File.write(signature_file, '%%% not base64 %%%')

      expect { signed.call }.to raise_error(failure, 'Invalid signature encoding: invalid base64')
    end

    it 'tolerates whitespace around the signature' do
      File.write(signature_file, "\n  #{File.read(signature_file)}  \n")

      expect(signed.call.registry_id).to eq('test')
    end

    it 'rejects signatures made by another key' do
      other = OpenSSL::PKey.generate_key('ED25519')
      File.write(signature_file, [other.sign(nil, 'x')].pack('m0'))

      expect { signed.call }.to raise_error(failure, 'Invalid manifest signature')
    end

    it 'requires no public keys for integrity-only trust' do
      expect(described_class.verify!(bundle_dir, trust: :integrity_only)).to be_a(Html2rss::Registry::Manifest)
    end

    it 'identifies Ed25519 keys only', :aggregate_failures do
      expect(described_class.ed25519_key?(test_public_key)).to be(true)
      expect(described_class.ed25519_key?(OpenSSL::PKey::RSA.generate(2048))).to be(false)
      expect(described_class.ed25519_key?('ED25519')).to be(false)
    end
  end
end
