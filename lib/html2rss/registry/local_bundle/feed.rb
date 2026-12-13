# frozen_string_literal: true

require 'pathname'
require 'yaml'

module Html2rss
  module Registry
    class LocalBundle
      ##
      # Owns what a bundled feed is: its +configs/<registry.id>.yml+ path, a usable id, a config that may be
      # kept, and the verbatim texts an {LocalBundle#import} reads.
      module Feed
        module_function

        ##
        # @param candidate [#to_s]
        # @return [String] the usable +registry.id+
        # @raise [InvalidIdError]
        def valid_id!(candidate)
          id = candidate.to_s
          return id if Config::Validator.registry_id?(id)

          raise InvalidIdError, "Feed id #{id.inspect} must match #{Config::Validator::REGISTRY_ID_FORMAT.inspect} " \
                                'with no empty or dot-only path segment, ' \
                                'none ending in .yml or containing .tmp-.'
        end

        ##
        # @param id [#to_s]
        # @return [String] the bundle-relative config path
        def path(id) = "configs/#{valid_id!(id)}.yml"

        ##
        # @param path [String] bundle-relative config path
        # @return [String]
        def id_of(path) = path.delete_prefix('configs/').delete_suffix('.yml')

        ##
        # @param file [String] absolute config path
        # @return [Array(Hash, Time)] the saved config and its mtime; +[{}, nil]+ when the file is gone
        def read(file)
          [YAML.safe_load_file(file, symbolize_names: true), File.mtime(file)]
        rescue Errno::ENOENT
          [{}, nil]
        end

        ##
        # Rejects, before anything is written, a path that cannot be created: it is an existing directory, or
        # it sits below an existing non-directory.
        #
        # @param directory [String] bundle root
        # @param paths [Array<String>] bundle-relative config paths
        # @return [void]
        # @raise [IdCollisionError]
        def ensure_writable!(directory, paths)
          blocked = paths.find { blocked?(directory, _1) }
          raise IdCollisionError, "Feed #{id_of(blocked)} collides with an existing path in the bundle." if blocked
        end

        def blocked?(directory, path)
          return true if File.directory?(File.join(directory, path))

          Pathname.new(File.dirname(path)).descend.any? do |parent|
            location = File.join(directory, parent.to_s)
            File.exist?(location) && !File.directory?(location)
          end
        end

        ##
        # Removes the emptied directories above a deleted config, up to but never including +configs/+.
        #
        # @param directory [String] bundle root
        # @param path [String] the deleted config's bundle-relative path
        # @return [void]
        def prune_empty_dirs(directory, path)
          dir = File.dirname(File.join(directory, path))
          while dir.start_with?(File.join(directory, 'configs/')) && Dir.empty?(dir)
            Dir.rmdir(dir)
            dir = File.dirname(dir)
          end
        end

        ##
        # @param config [Hash{Symbol => Object}]
        # @return [void]
        # @raise [InvalidFeedError] unless the config fetches its url and validates
        def validate!(config)
          local = config[:strategy].to_s == 'local_file' || config.dig(:request, :local_file_path)
          raise InvalidFeedError, "A saved feed must fetch its url; local-file configs can't be saved." if local

          report = Config.validate(config)
          raise InvalidFeedError, "Config does not validate: #{report.issues.join('; ')}" unless report.success?
        end

        ##
        # @param yaml_texts [Array<String>]
        # @return [Hash{String => String}] config path => verbatim text, every text validated
        # @raise [InvalidFeedError, InvalidIdError] on an unreadable, invalid or duplicate feed
        def parse_all!(yaml_texts)
          yaml_texts.each_with_object({}) do |text, files|
            config = parse!(text)
            require_identity!(config)
            path = path(config.dig(:registry, :id))
            raise InvalidFeedError, "Duplicate registry.id #{id_of(path)} in the import." if files.key?(path)

            validate!(config)
            files[path] = text
          end
        end

        ##
        # @param config [Hash{Symbol => Object}]
        # @return [void]
        # @raise [InvalidFeedError] naming each of +registry.id+ and +directory.title+ the config lacks
        def require_identity!(config)
          missing = { 'registry.id' => %i[registry id], 'directory.title' => %i[directory title] }
                    .select { |_, keys| config.dig(*keys).to_s.empty? }.keys
          return if missing.empty?

          raise InvalidFeedError, "An imported feed needs #{missing.join(' and ')}."
        end

        ##
        # @param text [String]
        # @return [Hash{Symbol => Object}]
        def parse!(text)
          config = YAML.safe_load(text, symbolize_names: true)
          return config if config.is_a?(Hash)

          raise InvalidFeedError, 'A feed config must be a YAML mapping.'
        rescue Psych::Exception => error
          raise InvalidFeedError, "Feed config is not readable YAML: #{error.message}"
        end
      end
    end
  end
end
