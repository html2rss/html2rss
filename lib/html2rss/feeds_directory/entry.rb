# frozen_string_literal: true

module Html2rss
  class FeedsDirectory
    Entry = Data.define(:id, :url, :title, :saved_at, :digest, :invalid)

    ##
    # One listed feed, in the wire shape CLI and MCP render.
    class Entry
      ##
      # A listed file deleted by hand (or vanishing while reading) still lists, with no url, title or time. One
      # edited into invalid YAML or a non-mapping lists with its +invalid+ reason (never its path).
      #
      # @param path [String] feeds-directory-relative config path
      # @param file [String] its absolute path
      # @param digest [String] the digest the manifest lists
      # @return [Entry]
      def self.read(path, file, digest)
        id = Feed.id_of(path)
        config, saved_at, invalid = Feed.read(file)
        new(id:, url: config.dig(:channel, :url),
            title: config.dig(:channel, :title) || config.dig(:directory, :title) || (id if saved_at),
            saved_at:, digest:, invalid:)
      end

      # @param invalid [String, nil] why a hand-edited config cannot be read; nil for a usable one
      # @param fields [Hash] the other members
      # @option fields [String] :id the feed id
      def initialize(invalid: nil, **fields) = super

      ##
      # @return [String] the config path relative to the feeds directory, e.g. +configs/example.com/news.yml+
      def path = Feed.path(id)

      ##
      # @return [Hash{Symbol => String, nil}] +saved_at+ is the file mtime in ISO 8601 (UTC); +invalid+ is
      #   present only for an unreadable config
      def to_h
        wire = { id:, url:, title:, saved_at: saved_at&.utc&.iso8601, digest: }
        invalid ? wire.merge(invalid:) : wire
      end
    end
  end
end
