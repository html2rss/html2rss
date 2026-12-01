# frozen_string_literal: true

module Html2rss
  module Registry
    class LocalBundle
      Entry = Data.define(:id, :url, :title, :saved_at, :digest)

      ##
      # One listed feed, in the wire shape CLI and MCP render.
      class Entry
        ##
        # @return [Hash{Symbol => String, nil}] +saved_at+ is the file mtime in ISO 8601 (UTC)
        def to_h = { id:, url:, title:, saved_at: saved_at&.utc&.iso8601, digest: }
      end
    end
  end
end
