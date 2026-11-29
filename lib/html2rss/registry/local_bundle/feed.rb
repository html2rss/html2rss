# frozen_string_literal: true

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
          return id if FeedId.usable?(id)

          raise InvalidIdError, "Feed id #{id.inspect} must match #{Config::Validator::REGISTRY_ID_FORMAT.inspect} " \
                                'with no empty or dot-only path segment.'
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
        # @param config [Hash{Symbol => Object}]
        # @return [void]
        # @raise [InvalidFeedError] unless the config fetches its url, names a directory title and validates
        def validate!(config)
          local = config[:strategy].to_s == 'local_file' || config.dig(:request, :local_file_path)
          raise InvalidFeedError, "A saved feed must fetch its url; local-file configs can't be saved." if local
          raise InvalidFeedError, 'A saved feed needs directory.title.' if config.dig(:directory, :title).to_s.empty?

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
            path = path(config.dig(:registry, :id))
            raise InvalidFeedError, "Duplicate registry.id #{id_of(path)} in the import." if files.key?(path)

            validate!(config)
            files[path] = text
          end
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
