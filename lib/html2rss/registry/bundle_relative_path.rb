# frozen_string_literal: true

module Html2rss
  module Registry
    ##
    # Validates and resolves bundle-relative paths under +configs/+.
    module BundleRelativePath
      # Directory inside a bundle that holds the config files.
      CONFIGS_DIR = 'configs'

      # Path segments that step out of or stay in place instead of naming a file.
      DOT_SEGMENTS = ['.', '..'].freeze

      module_function

      ##
      # The single owner of path safety: after this, the path is +configs/+ plus one or more plain segments.
      #
      # @param relative_path [String, Symbol]
      # @return [String] normalized relative path
      # @raise [InvalidManifest] when the path is not a safe configs/ entry
      def validate_config_path!(relative_path)
        path = relative_path.to_s.delete_prefix('./')
        segments = path.split('/', -1)
        unless segments.first == CONFIGS_DIR && segments.size > 1 && segments.none?(&:empty?)
          raise InvalidManifest, "Invalid file path #{relative_path.inspect}"
        end
        raise InvalidManifest, "Path traversal in #{path.inspect}" if segments.intersect?(DOT_SEGMENTS)

        path
      end

      ##
      # @param bundle_dir [String]
      # @param relative_path [String, Symbol]
      # @return [String] absolute path under +bundle_dir/configs/+
      # @raise [InvalidManifest] when the path is not a safe configs/ entry
      def resolve_config!(bundle_dir, relative_path)
        File.expand_path(validate_config_path!(relative_path), bundle_dir)
      end
    end
  end
end
