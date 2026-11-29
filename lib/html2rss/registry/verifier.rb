# frozen_string_literal: true

require 'digest'
require 'openssl'

module Html2rss
  module Registry
    ##
    # Verifies registry bundle integrity and optional Ed25519 signatures.
    module Verifier
      ##
      # @param bundle_dir [String]
      # @param trust [Symbol] +:signed+ or +:integrity_only+
      # @param public_keys [Hash{String => OpenSSL::PKey::PKey}] key id => public key
      # @return [Manifest] verified manifest
      def self.verify!(bundle_dir, trust:, public_keys: {})
        manifest = load_manifest(bundle_dir)
        verify_signature!(bundle_dir, manifest, trust:, public_keys:)
        verify_files!(bundle_dir, manifest)
        manifest
      end

      ##
      # @param bundle_dir [String]
      # @return [Manifest]
      def self.load_manifest(bundle_dir)
        path = File.join(bundle_dir, Manifest::MANIFEST_FILE)
        raise VerificationError, "Missing #{Manifest::MANIFEST_FILE}" unless File.file?(path)

        Manifest.parse(File.read(path))
      end

      ##
      # @param bundle_dir [String]
      # @param manifest [Manifest]
      # @param trust [Symbol]
      # @param public_keys [Hash{String => OpenSSL::PKey::PKey}]
      # @return [void]
      def self.verify_signature!(bundle_dir, manifest, trust:, public_keys:)
        case trust
        in :integrity_only
          nil
        in :signed
          verify_ed25519_signature!(bundle_dir, manifest, public_keys:)
        else
          raise VerificationError, "Unknown trust mode: #{trust.inspect}"
        end
      end

      ##
      # @param bundle_dir [String]
      # @param manifest [Manifest]
      # @param public_keys [Hash{String => OpenSSL::PKey::PKey}]
      # @return [void]
      def self.verify_ed25519_signature!(bundle_dir, manifest, public_keys:)
        public_key = public_keys.fetch(manifest.public_key_id) do
          raise VerificationError, "Unknown public_key_id: #{manifest.public_key_id}"
        end
        ensure_ed25519_public_key!(public_key)

        valid = public_key.verify(nil, read_signature!(bundle_dir), manifest.canonical_bytes)
        raise VerificationError, 'Invalid manifest signature' unless valid
      end

      ##
      # @param bundle_dir [String]
      # @return [String] decoded signature bytes
      def self.read_signature!(bundle_dir)
        signature_path = File.join(bundle_dir, Manifest::SIGNATURE_FILE)
        raise VerificationError, "Missing #{Manifest::SIGNATURE_FILE}" unless File.file?(signature_path)

        File.read(signature_path).strip.unpack1('m0')
      rescue ArgumentError => error
        raise VerificationError, "Invalid signature encoding: #{error.message}"
      end

      ##
      # @param bundle_dir [String]
      # @param manifest [Manifest]
      # @return [void]
      def self.verify_files!(bundle_dir, manifest)
        manifest.files.each do |relative_path, expected_digest|
          absolute_path = BundleRelativePath.resolve_config!(bundle_dir, relative_path)
          raise VerificationError, "Missing file #{relative_path}" unless File.file?(absolute_path)

          actual_digest = Digest::SHA256.file(absolute_path).hexdigest
          next if actual_digest == expected_digest

          raise VerificationError, "Digest mismatch for #{relative_path}"
        end
      end

      ##
      # @param public_key [OpenSSL::PKey::PKey]
      # @return [void]
      def self.ensure_ed25519_public_key!(public_key)
        return if ed25519_key?(public_key)

        raise VerificationError, 'Public key must be Ed25519'
      end

      ##
      # @param key [OpenSSL::PKey::PKey]
      # @return [Boolean]
      def self.ed25519_key?(key)
        key.is_a?(OpenSSL::PKey::PKey) && key.oid == 'ED25519'
      end
      private_class_method :load_manifest, :verify_signature!, :verify_ed25519_signature!, :read_signature!,
                           :verify_files!, :ensure_ed25519_public_key!
    end
  end
end
