# frozen_string_literal: true

module Html2rss
  module Registry
    # Base error for registry bundle operations.
    class Error < Html2rss::Error; end

    # Raised when manifest parsing or emission fails.
    class ManifestError < Error; end

    # Raised when a config path escapes the bundle.
    class VerificationError < Error; end
  end
end
