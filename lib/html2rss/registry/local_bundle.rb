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
    # CLI and MCP render the same {Entry} values. The manifest is the list of record and the commit point.
    # Every write holds an exclusive +flock+ on +<dir>/.lock+, validates everything first (all or nothing),
    # writes each config to a temp file beside its target and renames it over it, and writes the manifest last
    # the same way. An IO error in the middle of a write can leave force-overwritten configs with stale digests
    # and new files unlisted until the next successful write. A +remove+ rewrites the manifest first, then
    # deletes the file, so a crash leaves at most an unlisted file. A concurrent verifying reader can also see
    # a digest mismatch while a force-overwrite waits for its manifest. An empty bundle has no +manifest.json+
    # (a registry.v1 manifest must list a file). A corrupt +manifest.json+ raises {ManifestError}; delete it and
    # save again to recover.
    class LocalBundle
      # Lock file inside the bundle directory (never listed in the manifest).
      LOCK_FILE = '.lock'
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

      # @return [String] the absolute bundle root
      attr_reader :directory

      # @param directory [String] bundle root
      def initialize(directory)
        @directory = File.expand_path(directory)
      end

      ##
      # Agent path: writes +raw_config+ as feed +id+ (id derived, config serialized, no +directory+ injected).
      #
      # @param raw_config [Hash{Symbol => Object}] a config that built a non-empty feed
      # @param id [String, nil] defaults to the config's +registry.id+, then {FeedId.default} of +channel.url+
      # @param force [Boolean] replace an existing feed with the same id
      # @param directory [Hash, nil] catalog +directory.*+ metadata, merged over the config's own; a feed is
      #   listed in a catalog only when the config or this option carries it
      # @return [Entry]
      def save(raw_config, id: nil, force: false, directory: nil)
        config = identified(raw_config, id, directory)
        path = Feed.path(config.dig(:registry, :id))
        locked do
          Feed.ensure_writable!(@directory, [path])
          ensure_free!([path], force)
          put(path => Config.to_yaml(config))
          entry_for(path, manifest_files)
        end
      end

      ##
      # Operator path: stores each YAML text verbatim (the digest is of the source bytes) under its own
      # +registry.id+, all or nothing. Nothing is derived: +registry.id+ and
      # +directory.title+ must already be there.
      #
      # @param yaml_texts [Array<String>] one feed config per text
      # @param force [Boolean] replace listed feeds with the same id (default: raise {IdCollisionError})
      # @return [Array<String>] the imported ids, sorted
      # @raise [InvalidFeedError, InvalidIdError, IdCollisionError] before anything is written
      def import(yaml_texts, force: false)
        files = Feed.parse_all!(yaml_texts)
        locked do
          Feed.ensure_writable!(@directory, files.keys)
          ensure_free!(files.keys, force)
          put(files)
        end
        files.keys.map { Feed.id_of(_1) }.sort
      end

      ##
      # @return [Array<Entry>] the listed feeds, sorted by id
      def list = manifest_files.then { |files| files.keys.map { entry_for(_1, files) } }.sort_by(&:id)

      ##
      # @param id [String]
      # @return [Entry] the removed feed
      # @raise [UnknownIdError] when the id is not listed
      def remove(id)
        path = Feed.path(id)
        locked do
          files = manifest_files
          raise UnknownIdError, "No saved feed #{id}." unless files.key?(path)

          entry_for(path, files).tap { drop(path) }
        end
      end

      private

      def ensure_free!(paths, force)
        return if force

        listed = listed_paths
        taken = paths.find { listed.include?(_1) || File.exist?(absolute(_1)) }
        raise IdCollisionError, "Feed #{Feed.id_of(taken)} already exists; pass force." if taken
      end

      def put(files)
        files.each { |path, content| write_atomic(absolute(path), content) }
        write_manifest(listed_paths | files.keys)
      end

      def drop(path)
        write_manifest(listed_paths - [path])
        FileUtils.rm_f(absolute(path))
        Feed.prune_empty_dirs(@directory, path)
      end

      def manifest_files = manifest&.files || {}

      def listed_paths = manifest_files.keys

      # A listed file that was deleted by hand (or vanishes while reading) still lists, with no url, title or
      # time. +files+ is one read of the manifest's path => digest map.
      def entry_for(path, files) = Entry.read(path, absolute(path), files.fetch(path))

      # The config as saved: +registry.id+ is added; +directory+ is kept only when the caller supplied it.
      def identified(raw_config, explicit, directory)
        id = Feed.valid_id!(explicit || raw_config.dig(:registry,
                                                       :id) || FeedId.default(raw_config.dig(:channel, :url)))
        catalog = raw_config.fetch(:directory, {}).merge(directory || {})
        identified = raw_config.merge(registry: raw_config.fetch(:registry, {}).merge(id:))
        (catalog.empty? ? identified : identified.merge(directory: catalog)).tap { Feed.validate!(_1) }
      end

      def absolute(path) = BundleRelativePath.resolve_config!(@directory, path)

      def manifest_path = File.join(@directory, Manifest::MANIFEST_FILE)

      def manifest
        Manifest.parse(File.read(manifest_path)) if File.file?(manifest_path)
      end

      # Digests come from {Manifest.file_index}. A listed file deleted by hand is pruned; an empty list
      # leaves no manifest.
      def write_manifest(paths)
        present = paths.select { File.file?(absolute(_1)) }
        return FileUtils.rm_f(manifest_path) if present.empty?

        built = Manifest.build(
          file_index: Manifest.file_index(@directory, present),
          registry_id: REGISTRY_ID, version: next_version, public_key_id: PUBLIC_KEY_ID
        )
        write_atomic(manifest_path, built.to_json)
      end

      # The clock version, or one more than the previous manifest's when the clock has not moved past it.
      def next_version = [Time.now.utc.strftime(VERSION_FORMAT).to_i, manifest&.version.to_s.to_i + 1].max.to_s

      def write_atomic(path, content)
        FileUtils.mkdir_p(File.dirname(path))
        temp = "#{path}.tmp-#{Process.pid}"
        File.binwrite(temp, content)
        File.rename(temp, path)
      ensure
        FileUtils.rm_f(temp) if temp
      end

      # Runs the block holding the exclusive lock in the bundle directory.
      def locked
        FileUtils.mkdir_p(@directory)
        File.open(File.join(@directory, LOCK_FILE), File::CREAT | File::RDWR) do |lock|
          lock.flock(File::LOCK_EX)
          yield
        end
      end
    end
  end
end
