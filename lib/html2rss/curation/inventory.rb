# frozen_string_literal: true

require 'fileutils'
require 'time'
require 'yaml'

module Html2rss
  module Curation
    ##
    # The local feed inventory: the feeds an agent shipped with +apply(save: true)+, kept in
    # +$HTML2RSS_REGISTRY_DIR+ as a registry.v1 bundle (YAML files under +configs/+ plus an unsigned +manifest.json+
    # built by {Registry::Manifest}) that a later +:integrity_only+ load can mount.
    #
    # CLI and MCP render the same {Entry} values; the manifest is the list of record. A save writes the
    # config, then the manifest; a remove rewrites the manifest first, so a crash leaves at most an unlisted
    # file, never a manifest naming a missing one. An empty inventory has no +manifest.json+ (a registry.v1
    # manifest must list a file).
    class Inventory
      # Environment variable naming the inventory directory.
      ENV_KEY = 'HTML2RSS_REGISTRY_DIR'
      # +registry_id+ written into the manifest.
      REGISTRY_ID = 'local'
      # +public_key_id+ of the unsigned manifest (+:integrity_only+ never looks the key up).
      PUBLIC_KEY_ID = 'local-unsigned'

      # Raised on an inventory call that cannot proceed; a terminal input problem for the caller.
      class Error < Html2rss::InvalidOption; end

      # Raised when +HTML2RSS_REGISTRY_DIR+ is unset.
      class NotConfiguredError < Error; end

      # Raised when a feed id is not a usable +registry.id+.
      class InvalidIdError < Error; end

      # Raised when saving over an existing feed id without +force+.
      class IdCollisionError < Error; end

      # Raised when removing an id the inventory does not list.
      class UnknownIdError < Error; end

      # Raised when the config to save does not validate.
      class InvalidFeedError < Error; end

      class << self
        ##
        # @return [Boolean] whether the inventory directory is configured (never its path)
        def configured? = !ENV.fetch(ENV_KEY, '').strip.empty?

        ##
        # @return [Inventory] the inventory in +HTML2RSS_REGISTRY_DIR+
        # @raise [NotConfiguredError] when it is unset
        def from_env
          unless configured?
            raise NotConfiguredError,
                  "Set #{ENV_KEY} to a writable directory to keep a feed inventory."
          end

          new(ENV.fetch(ENV_KEY).strip)
        end

        ##
        # The default feed id: URL host plus path, lowercased, e.g. +example.com/news+.
        #
        # @param url [String]
        # @return [String]
        def default_id(url)
          uri = URI.parse(url.to_s)
          slug = "#{uri.host}#{uri.path}".downcase.gsub(%r{[^a-z0-9._/-]+}, '-').squeeze('/')
          slug.gsub(%r{\A[/.-]+|[/.-]+\z}, '')
        rescue URI::InvalidURIError
          ''
        end
      end

      # @param directory [String] inventory root
      def initialize(directory)
        @directory = File.expand_path(directory)
      end

      ##
      # Writes +raw_config+ as feed +id+ and rewrites the manifest.
      #
      # @param raw_config [Hash{Symbol => Object}] a config that built a non-empty feed
      # @param id [String, nil] defaults to the config's +registry.id+, then {.default_id} of +channel.url+
      # @param force [Boolean] replace an existing feed with the same id
      # @return [Entry]
      def save(raw_config, id: nil, force: false)
        config = identified(raw_config, id)
        id = config.dig(:registry, :id)
        path = relative_path(id)
        if !force && taken?(path)
          raise IdCollisionError,
                "Feed #{config.dig(:registry, :id)} already exists; pass force."
        end

        write_atomic(absolute(path), Config.to_yaml(config))
        write_manifest(listed_paths | [path])
        entry_for(path)
      end

      ##
      # @return [Array<Entry>] the listed feeds, sorted by id
      def list = listed_paths.map { |path| entry_for(path) }.sort_by(&:id)

      ##
      # @param id [String]
      # @return [Entry] the removed feed
      # @raise [UnknownIdError] when the id is not listed
      def remove(id)
        path = relative_path(id)
        raise UnknownIdError, "No saved feed #{id}." unless listed_paths.include?(path)

        entry = entry_for(path)
        write_manifest(listed_paths - [path])
        FileUtils.rm_f(absolute(path))
        entry
      end

      private

      def identified(raw_config, explicit)
        id = valid_id!(explicit || raw_config.dig(:registry,
                                                  :id) || self.class.default_id(raw_config.dig(:channel, :url)))
        raw_config.merge(registry: raw_config.fetch(:registry, {}).merge(id:)).tap { validate!(_1) }
      end

      def valid_id!(candidate)
        id = candidate.to_s
        if id.match?(Config::Validator::REGISTRY_ID_FORMAT) && id.split('/', -1).none? { _1.match?(/\A\.*\z/) }
          return id
        end

        raise InvalidIdError, "Feed id #{id.inspect} must match #{Config::Validator::REGISTRY_ID_FORMAT.inspect} " \
                              'with no empty or dot-only path segment.'
      end

      def validate!(config)
        local = config[:strategy].to_s == 'local_file' || config.dig(:request, :local_file_path)
        raise InvalidFeedError, "A saved feed must fetch its url; local-file configs can't be saved." if local

        report = Config.validate(config)
        raise InvalidFeedError, "Config does not validate: #{report.issues.join('; ')}" unless report.success?
      end

      def relative_path(id)
        Registry::BundleRelativePath.validate_config_path!("configs/#{valid_id!(id)}.yml")
      end

      def absolute(path) = Registry::BundleRelativePath.resolve_config!(@directory, path)

      def taken?(path) = listed_paths.include?(path) || File.exist?(absolute(path))

      def manifest_path = File.join(@directory, Registry::Manifest::MANIFEST_FILE)

      def manifest
        Registry::Manifest.parse(File.read(manifest_path)) if File.file?(manifest_path)
      end

      def listed_paths = manifest&.files&.keys || []

      def entry_for(path)
        config = YAML.safe_load_file(absolute(path), symbolize_names: true)
        Entry.new(id: config.dig(:registry, :id), url: config.dig(:channel, :url), title: config.dig(:channel, :title),
                  saved_at: File.mtime(absolute(path)), digest: manifest.files.fetch(path))
      end

      # Digests come from {Registry::Manifest.file_index}; an empty list leaves no manifest.
      def write_manifest(paths)
        return FileUtils.rm_f(manifest_path) if paths.empty?

        built = Registry::Manifest.build(
          file_index: Registry::Manifest.file_index(@directory, paths.sort),
          registry_id: REGISTRY_ID, version: (Time.now.to_f * 1000).to_i.to_s, public_key_id: PUBLIC_KEY_ID
        )
        write_atomic(manifest_path, built.to_json)
      end

      def write_atomic(path, content)
        FileUtils.mkdir_p(File.dirname(path))
        temp = "#{path}.tmp-#{Process.pid}"
        File.write(temp, content)
        File.rename(temp, path)
      ensure
        FileUtils.rm_f(temp) if temp
      end
    end
  end
end
