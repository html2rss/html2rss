# frozen_string_literal: true

module Html2rss
  ##
  # Path safety under +configs/+ is owned by {BundleRelativePath}.
  #
  # {include:file:lib/html2rss/registry/README.md}
  module Registry
    # A manifest document or one of its file entries is malformed (missing field, bad digest, unsafe path).
    class InvalidManifest < Html2rss::ConfigError; end

    # A resolved bundle path leaves +configs/+.
    class PathEscapesBundle < Html2rss::ConfigError; end
  end
end
