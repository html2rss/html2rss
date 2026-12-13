# frozen_string_literal: true

require 'fileutils'
require 'pathname'
require 'yaml'

module Html2rss
  class FeedsDirectory
    ##
    # Owns what a feeds directory feed is: its +configs/<registry.id>.yml+ path, a usable id, a config that may be
    # kept, and the verbatim texts an {FeedsDirectory#import} reads.
    module Feed
      # Invalid-config reason for a file that is not YAML.
      UNREADABLE_YAML = 'not readable YAML'
      # Invalid-config reason for YAML that is not a mapping.
      NOT_A_MAPPING = 'not a YAML mapping'

      module_function

      ##
      # Runs the block, re-raising a filesystem error as {StorageError} with the directory path scrubbed.
      #
      # @param directory [String] feeds directory root
      # @return [Object] the block's value
      # @raise [StorageError]
      def guard(directory)
        yield
      rescue SystemCallError => error
        raise StorageError, "Feeds directory unusable: #{error.message.gsub(directory, '<feeds directory>')}"
      end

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
      # @return [String] the feeds-directory-relative config path
      def path(id) = "configs/#{valid_id!(id)}.yml"

      ##
      # @param path [String] feeds-directory-relative config path
      # @return [String]
      def id_of(path) = path.delete_prefix('configs/').delete_suffix('.yml')

      ##
      # A hand-edited file never raises: it reads as an empty config with the reason it is invalid. The reason
      # never carries the file's path.
      #
      # @param file [String] absolute config path
      # @return [Array(Hash, Time, String)] the saved config, its mtime and the invalid reason (nil when valid);
      #   +[{}, nil, nil]+ when the file is gone
      def read(file)
        config = YAML.safe_load_file(file, symbolize_names: true)
        return [config, File.mtime(file), nil] if config.is_a?(Hash)

        [{}, File.mtime(file), NOT_A_MAPPING]
      rescue Errno::ENOENT
        [{}, nil, nil]
      rescue Psych::Exception
        [{}, File.mtime(file), UNREADABLE_YAML]
      end

      ##
      # Writes +content+ to a temp file beside +path+ and renames it over +path+, so a reader never sees a
      # partial file.
      #
      # @param path [String] absolute target path
      # @param content [String]
      # @return [void]
      def write_atomic(path, content)
        FileUtils.mkdir_p(File.dirname(path))
        temp = "#{path}.tmp-#{Process.pid}"
        File.binwrite(temp, content)
        File.rename(temp, path)
      ensure
        FileUtils.rm_f(temp) if temp
      end

      ##
      # Rejects, before anything is written, a path that cannot be created: it is an existing directory, or
      # it sits below an existing non-directory.
      #
      # @param directory [String] feeds directory root
      # @param paths [Array<String>] feeds-directory-relative config paths
      # @return [void]
      # @raise [IdCollisionError]
      def ensure_writable!(directory, paths)
        blocked = paths.find { blocked?(directory, _1) }
        return unless blocked

        raise IdCollisionError,
              "Feed #{id_of(blocked)} collides with an existing path in the feeds directory."
      end

      # @param directory [String]
      # @param path [String]
      # @return [Boolean]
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
      # @param directory [String] feeds directory root
      # @param path [String] the deleted config's feeds-directory-relative path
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
      # @raise [InvalidFeedError] when the config has no +registry.id+ (nothing is derived)
      def require_identity!(config)
        return unless config.dig(:registry, :id).to_s.empty?

        raise InvalidFeedError, 'An imported feed needs registry.id.'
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

      private_class_method :blocked?, :require_identity!, :parse!
    end
  end
end
