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
  end
end
