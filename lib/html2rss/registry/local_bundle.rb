# frozen_string_literal: true

require 'fileutils'
require 'time'
require 'yaml'

module Html2rss
  module Registry
    ##
    # A writable local registry.v1 bundle: YAML feed files under +configs/+ plus an unsigned +manifest.json+
    # built by {Manifest}, which a later +:integrity_only+ load can mount.
    #
    # CLI and MCP render the same {Entry} values; the manifest is the list of record. A save writes the
    # config, then the manifest; a remove rewrites the manifest first, so a crash leaves at most an unlisted
    # file, never a manifest naming a missing one. An empty bundle has no +manifest.json+ (a registry.v1
    # manifest must list a file).
    class LocalBundle
      # +registry_id+ written into the manifest.
      REGISTRY_ID = 'local'
      # +public_key_id+ of the unsigned manifest (+:integrity_only+ never looks the key up).
      PUBLIC_KEY_ID = 'local'
      # +strftime+ format of the manifest +version+: UTC, sortable, readable, millisecond resolution.
      VERSION_FORMAT = '%Y%m%d%H%M%S%L'

      # Raised when a feed id is not a usable +registry.id+.
      class InvalidIdError < Html2rss::InvalidOption; end

      # Raised when saving over an existing feed id without +force+.
      class IdCollisionError < Html2rss::InvalidOption; end

      # Raised when removing an id the bundle does not list.
      class UnknownIdError < Html2rss::InvalidOption; end

      # Raised when the config to save does not validate.
      class InvalidFeedError < Html2rss::InvalidOption; end

      # Raised when the bundle directory cannot be renamed (it is a mount point or on another filesystem).
      class UnswappableDirectoryError < Html2rss::InvalidOption; end

      # @param directory [String] bundle root
      def initialize(directory)
        @directory = File.expand_path(directory)
      end

      ##
      # Agent path: writes +raw_config+ as feed +id+ (id derived, title defaulted, config serialized) in one
      # {#transaction}.
      #
      # @param raw_config [Hash{Symbol => Object}] a config that built a non-empty feed
      # @param id [String, nil] defaults to the config's +registry.id+, then {FeedId.default} of +channel.url+
      # @param force [Boolean] replace an existing feed with the same id
      # @return [Entry]
      def save(raw_config, id: nil, force: false)
        config = identified(raw_config, id)
        path = Feed.path(config.dig(:registry, :id))
        transaction do |stage|
          stage.ensure_free!(path, force)
          stage.put(path => Config.to_yaml(config))
        end
        entry_for(path)
      end

      ##
      # Operator path: stores each YAML text verbatim (the digest is of the source bytes) under its own
      # +registry.id+, all or nothing, in one transaction. Nothing is derived: +registry.id+ and
      # +directory.title+ must already be there.
      #
      # @param yaml_texts [Array<String>] one feed config per text
      # @param force [Boolean] replace listed feeds with the same id
      # @return [Array<String>] the imported ids, sorted
      # @raise [InvalidFeedError, InvalidIdError, IdCollisionError] before anything is written
      def import(yaml_texts, force: true)
        files = Feed.parse_all!(yaml_texts)
        transaction do |stage|
          files.each_key { stage.ensure_free!(_1, force) }
          stage.put(files)
        end
        files.keys.map { Feed.id_of(_1) }.sort
      end

      ##
      # @return [Array<Entry>] the listed feeds, sorted by id
      def list = listed_paths.map { |path| entry_for(path) }.sort_by(&:id)

      ##
      # @param id [String]
      # @return [Entry] the removed feed
      # @raise [UnknownIdError] when the id is not listed
      def remove(id)
        path = Feed.path(id)
        removed = nil
        transaction do |stage|
          raise UnknownIdError, "No saved feed #{id}." unless stage.listed_paths.include?(path)

          removed = stage.entry_for(path)
          stage.drop(path)
        end
        removed
      end

      protected

      # The methods below run on the staged copy inside a {#transaction}.

      def ensure_free!(path, force)
        return if force || !taken?(path)

        raise IdCollisionError, "Feed #{Feed.id_of(path)} already exists; pass force."
      end

      def put(files)
        files.each do |path, content|
          FileUtils.mkdir_p(File.dirname(absolute(path)))
          File.binwrite(absolute(path), content)
        end
        write_manifest(listed_paths | files.keys)
      end

      def drop(path)
        write_manifest(listed_paths - [path])
        FileUtils.rm_f(absolute(path))
      end

      def listed_paths = manifest&.files&.keys || []

      # A listed file that was deleted by hand still lists, with no url, title or time.
      def entry_for(path)
        file = absolute(path)
        config = File.file?(file) ? YAML.safe_load_file(file, symbolize_names: true) : {}
        Entry.new(id: Feed.id_of(path), url: config.dig(:channel, :url),
                  title: config.dig(:channel, :title), saved_at: (File.mtime(file) if File.file?(file)),
                  digest: manifest.files.fetch(path))
      end

      private

      # The config as saved: +registry.id+ and +directory.title+ (channel title, else the id) are what a
      # registry.v1 catalog load requires of every feed.
      def identified(raw_config, explicit)
        id = Feed.valid_id!(explicit || raw_config.dig(:registry,
                                                       :id) || FeedId.default(raw_config.dig(:channel, :url)))
        directory = { title: raw_config.dig(:channel, :title) || id }.merge(raw_config.fetch(:directory, {}))
        raw_config.merge(registry: raw_config.fetch(:registry, {}).merge(id:), directory:).tap { Feed.validate!(_1) }
      end

      def absolute(path) = BundleRelativePath.resolve_config!(@directory, path)

      def taken?(path) = listed_paths.include?(path) || File.exist?(absolute(path))

      def manifest_path = File.join(@directory, Manifest::MANIFEST_FILE)

      def manifest
        Manifest.parse(File.read(manifest_path)) if File.file?(manifest_path)
      end

      # Digests come from {Manifest.file_index}; an empty list leaves no manifest.
      def write_manifest(paths)
        return FileUtils.rm_f(manifest_path) if paths.empty?

        built = Manifest.build(
          file_index: Manifest.file_index(@directory, paths),
          registry_id: REGISTRY_ID, version: Time.now.utc.strftime(VERSION_FORMAT), public_key_id: PUBLIC_KEY_ID
        )
        File.write(manifest_path, built.to_json)
      end

      # Yields a bundle on a staged copy; {Swap} locks, then swaps the copy in.
      def transaction(&) = Swap.new(@directory).call { |stage| yield self.class.new(stage) }
    end
  end
end
