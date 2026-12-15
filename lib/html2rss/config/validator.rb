# frozen_string_literal: true

require 'dry-validation'
require 'tzinfo'

module Html2rss
  class Config
    # Validates the configuration hash using Dry::Validation.
    # The configuration options adhere to the documented schema in README.md.
    class Validator < Dry::Validation::Contract # rubocop:disable Metrics/ClassLength
      # URI format used for channel URL validation.
      URI_REGEXP = Url::URI_REGEXP
      # Allowed stylesheet MIME types.
      STYLESHEET_TYPES = FeedBuilder::Rss::Stylesheet::TYPES
      # Optional language tag: a two-letter language, then an optional script (`Hant`) and region (`CN`), each
      # in its canonical case (`en`, `en-US`, `zh-Hant`, `zh-Hans-CN`, `sr-Latn`).
      LANGUAGE_FORMAT_REGEX = /\A[a-z]{2}(-[A-Z][a-z]{3})?(-[A-Z]{2})?\z/
      # Baseline strategy-plan enum (:auto plus concrete RequestService strategies).
      BASE_STRATEGY_OPTIONS = Html2rss::FeedPipeline::StrategyPlan.accepted_names.freeze
      # Controlled vocabulary for catalog-only `directory.topics` (not RSS channel fields).
      DIRECTORY_TOPICS = Set[
        'sports', 'energy', 'tech', 'science', 'news', 'entertainment', 'jobs', 'finance',
        'security', 'travel', 'environment', 'consumer', 'civic', 'product', 'research',
        'health', 'culture', 'education', 'rights', 'transport'
      ].freeze
      # Allowed characters for explicit feed identity in `registry.id` (it is a bundle path).
      REGISTRY_ID_FORMAT = %r{\A[a-z0-9._/-]+\z}
      # JSON Schema `pattern` for +REGISTRY_ID_FORMAT+ (full-string match).
      REGISTRY_ID_JSON_SCHEMA_PATTERN = '^[a-z0-9._/-]+$'

      # Legacy feed names accepted as `registry.aliases`: URL names only, never file paths, so no slash and
      # mixed case is allowed. The leading alphanumeric also rules out empty and dot-only names.
      REGISTRY_ALIAS_FORMAT = /\A[A-Za-z0-9][A-Za-z0-9._-]*\z/
      # JSON Schema `pattern` for +REGISTRY_ALIAS_FORMAT+ (full-string match).
      REGISTRY_ALIAS_JSON_SCHEMA_PATTERN = '^[A-Za-z0-9][A-Za-z0-9._-]*$'
      # Longest accepted alias.
      REGISTRY_ALIAS_MAX_LENGTH = 128

      # A path segment is unusable in an id when it is empty or dot-only, ends in `.yml`, or holds `.tmp-`
      # (each would collide with a bundle file name or the temp files beside it).
      UNSAFE_ID_SEGMENT = /\A\.*\z|\.yml\z|\.tmp-/

      # Contract for the top-level `channel` section.
      ChannelConfig = Dry::Schema.Params do
        required(:url).filled(:string, format?: URI_REGEXP)
        optional(:title).maybe(:string)
        optional(:description).maybe(:string)
        optional(:language).maybe(:string, format?: LANGUAGE_FORMAT_REGEX)
        optional(:ttl).maybe(:integer, gt?: 0)
        optional(:time_zone).maybe(:string)
        optional(:author).maybe(:string)
        optional(:image).maybe(:string, format?: URI_REGEXP)
      end

      # Contract for catalog-only `directory` metadata (topics for feed directories).
      DirectoryConfig = Dry::Schema.Params do
        required(:title).filled(:string)
        optional(:summary).maybe(:string, max_size?: 160)
        optional(:topics).value(:array, min_size?: 1).each(:string, included_in?: DIRECTORY_TOPICS)
      end

      # Contract for explicit feed identity in bundled registry configs.
      RegistryConfig = Dry::Schema.Params do
        required(:id).filled(:string, format?: REGISTRY_ID_FORMAT)
        optional(:aliases).value(:array).each(:string, format?: REGISTRY_ALIAS_FORMAT,
                                                       max_size?: REGISTRY_ALIAS_MAX_LENGTH)
      end

      # Contract for a stylesheet entry in `stylesheets`.
      StylesheetConfig = Dry::Schema.Params do
        required(:href).filled(:string)
        required(:type).filled(:string, included_in?: STYLESHEET_TYPES)
        optional(:media).maybe(:string)
      end

      # Contract for Botasaurus-specific request options (OpenAPI ScrapeRequest minus url).
      BotasaurusRequestConfig = Dry::Schema.Params do
        config.validate_keys = true

        botasaurus = Html2rss::RequestService::BotasaurusContract

        optional(:execution_mode).filled(:string, included_in?: botasaurus::EXECUTION_MODES)
        optional(:navigation_mode).filled(:string, included_in?: botasaurus::NAVIGATION_MODES)
        optional(:max_retries).filled(:integer, gteq?: 0, lteq?: botasaurus::MAX_RETRIES)
        optional(:wait_for_selector).maybe(:string)
        optional(:wait_timeout_seconds).filled(
          :integer, gteq?: botasaurus::MIN_WAIT_TIMEOUT_SECONDS, lteq?: botasaurus::MAX_WAIT_TIMEOUT_SECONDS
        )
        %i[scroll block_images block_images_and_css block_trackers wait_for_complete_page_load headless].each do |key|
          optional(key).filled(:bool)
        end
        optional(:proxy).filled(:string, format?: botasaurus::PROXY_FORMAT)
        optional(:user_agent).filled(:string)
        optional(:window_size).hash do
          botasaurus::WINDOW_SIZE_PROPERTIES.each do |key|
            required(key).filled(:integer, gt?: 0)
          end
        end
        optional(:lang).filled(:string)
        optional(:timezone).filled(:string)
        optional(:caller).filled(:string)
        optional(:cookies).hash
        optional(:headers).hash
      end

      # JSON Schema export adapter for +BotasaurusRequestConfig+ (params schemas have no json_schema).
      class BotasaurusRequestExport < Dry::Validation::Contract
        params(BotasaurusRequestConfig)
      end

      # Contract for the top-level `request` section.
      RequestConfig = Dry::Schema.Params do
        optional(:max_redirects).filled(:integer, gteq?: 0)
        optional(:max_requests).filled(:integer, gt?: 0)
        optional(:total_timeout_seconds).filled(:integer, gt?: 0)
        optional(:botasaurus).hash
        optional(:local_file_path).filled(:string)
      end

      # Contract for the opt-in `enrich` section (article-page metadata for items missing date, author or image).
      EnrichConfig = Dry::Schema.Params do
        optional(:article_metadata).filled(:bool)
        optional(:max_fetches).filled(:integer, gt?: 0, lteq?: Html2rss::FeedPipeline::Enrichment::MAX_FETCHES)
      end

      # Contract for one `filters.exclude` entry.
      ExcludeFilter = Dry::Schema.Params do
        required(:field).filled(:string, included_in?: Config::Filters::FIELDS)
        required(:contains).filled(:string)
      end

      # Contract for the top-level `filters` section.
      FiltersConfig = Dry::Schema.Params do
        optional(:exclude).array(ExcludeFilter)
      end

      # The one owner of whether +id+ is a usable `registry.id`: the allowed characters plus the segment
      # rules of {UNSAFE_ID_SEGMENT}.
      #
      # @param id [String]
      # @return [Boolean]
      def self.registry_id?(id)
        id.match?(REGISTRY_ID_FORMAT) && id.split('/', -1).none?(UNSAFE_ID_SEGMENT)
      end

      # The one owner of whether +name+ is a usable `registry.aliases` entry (a URL name, never a path).
      #
      # @param name [String]
      # @return [Boolean]
      def self.registry_alias?(name)
        name.size <= REGISTRY_ALIAS_MAX_LENGTH && name.match?(REGISTRY_ALIAS_FORMAT)
      end

      params do
        optional(:strategy).filled(:symbol)
        required(:channel).hash(ChannelConfig)
        optional(:directory).hash(DirectoryConfig)
        optional(:registry).hash(RegistryConfig)
        optional(:headers).hash
        optional(:parameters).hash
        optional(:stylesheets).array(StylesheetConfig)
        optional(:auto_source).hash(Config::AutoSourceContract)
        optional(:selectors).hash
        optional(:dynamic_params_error).maybe(:string)
        optional(:request).hash(RequestConfig)
        optional(:enrich).hash(EnrichConfig)
        optional(:filters).hash(FiltersConfig)
      end

      rule(:headers) do
        value&.each do |key, header_value|
          unless header_value.is_a?(String)
            key([:headers, key]).failure("must be a String, but got #{header_value.class}")
          end
        end
      end

      rule(:parameters) do
        value&.each do |name, definition|
          if !definition.is_a?(Hash)
            key([:parameters, name]).failure('must be a mapping with optional type and default')
          elsif definition.key?(:type) && !definition[:type].is_a?(String)
            key([:parameters, name, :type]).failure('must be a string')
          end
        end
      end

      rule(:registry) do
        next unless value

        unless Validator.registry_id?(value[:id])
          key(%i[registry id])
            .failure('must not have empty or dot-only segments, or segments ending in .yml or containing .tmp-')
        end
        value[:aliases].to_a.each_with_index do |name, index|
          next if Validator.registry_alias?(name)

          key([:registry, :aliases, index])
            .failure('must be up to 128 letters, digits, ".", "_" or "-" and start with a letter or digit')
        end
        aliases = value[:aliases].to_a
        key(%i[registry aliases]).failure('must not repeat the id') if aliases.include?(value[:id])
        key(%i[registry aliases]).failure('must not contain duplicates') if aliases.uniq.size != aliases.size
      end

      rule(:dynamic_params_error) do
        base.failure(value) if value
      end

      rule(:strategy) do
        next if value.nil?
        next if Html2rss::FeedPipeline::StrategyPlan.valid?(value)

        key.failure("must be one of: #{BASE_STRATEGY_OPTIONS.join(', ')}")
      end

      # Ensure at least one of :selectors or :auto_source is present.
      rule(:selectors, :auto_source) do
        unless values.key?(:selectors) || values.key?(:auto_source)
          base.failure("Configuration must include at least 'selectors' or 'auto_source'")
        end
      end

      rule(:selectors) do
        next unless value

        result = Config::SelectorsValidator.call(value)
        next if result.success?

        result.errors.each do |error|
          key([:selectors, *error.path]).failure(error.text)
        end
      end

      rule(request: :botasaurus) do
        next unless value

        result = BotasaurusRequestConfig.call(value)
        next if result.success?

        result.errors.each do |error|
          key([:request, :botasaurus, *error.path]).failure(error.text)
        end
      end

      rule(auto_source: :scraper) do
        next unless value

        result = Config::AutoSourceScraperContract.call(value)
        next if result.success?

        result.errors.each do |error|
          key([:auto_source, :scraper, *error.path]).failure(error.text)
        end
      end

      # URL validation delegated to Url class
      rule(:channel) do
        if (url_string = values.dig(:channel, :url)) && !url_string.empty?
          begin
            Html2rss::Url.for_channel(url_string)
          rescue Html2rss::InvalidUrl => error
            key(%i[channel url]).failure(error.message)
          end
        end

        if (image_string = values.dig(:channel, :image)) && !image_string.empty?
          begin
            Html2rss::Url.from_absolute_web(image_string)
          rescue Html2rss::InvalidUrl => error
            key(%i[channel image]).failure(error.message)
          end
        end

        if (time_zone = values.dig(:channel, :time_zone)) && !time_zone.empty?
          begin
            TZInfo::Timezone.get(time_zone)
          rescue TZInfo::InvalidTimezoneIdentifier
            key(%i[channel time_zone]).failure('is not a known IANA time zone identifier')
          end
        end
      end
    end
  end
end
