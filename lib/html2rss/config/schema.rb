# frozen_string_literal: true

require 'dry-validation'
require 'json'

module Html2rss
  class Config
    ##
    # JSON export adapter from the runtime validators to the packaged schema artifact.
    module Schema
      # Canonical filename for the exported config JSON schema artifact.
      SCHEMA_FILENAME = 'html2rss-config.schema.json'

      ##
      # Returns the exported configuration JSON Schema.
      #
      # @return [Hash{String => Object}] JSON Schema represented as a Ruby hash
      def self.json_schema
        load_json_schema_extension!
        Builder.call
      end

      ##
      # Returns the exported JSON Schema as JSON.
      #
      # @param pretty [Boolean] whether to pretty-print the JSON output
      # @return [String] serialized JSON Schema
      def self.json_schema_json(pretty: true)
        pretty ? JSON.pretty_generate(json_schema) : JSON.generate(json_schema)
      end

      ##
      # Resolves the packaged schema path used by downstream tools.
      #
      # @return [String] absolute path to the packaged JSON schema file
      def self.path
        search_path = File.expand_path(__dir__)

        loop do
          candidate = File.join(search_path, 'schema', SCHEMA_FILENAME)
          return candidate if File.exist?(candidate)

          parent_path = File.dirname(search_path)
          break if parent_path == search_path

          search_path = parent_path
        end

        File.expand_path("../../../schema/#{SCHEMA_FILENAME}", __dir__)
      end

      # @return [void]
      def self.load_json_schema_extension!
        require 'dry/schema/extensions/json_schema'
        Dry::Schema.load_extensions(:json_schema)
      end

      ##
      # Orchestrates schema assembly from runtime validator contracts plus
      # client-facing overlays.
      # rubocop:disable-next Metrics/ClassLength -- overlay assembly stays in one builder
      class Builder
        class << self
          # @return [Hash{String => Object}] fully assembled JSON schema hash
          def call
            new.call
          end
        end

        # @return [Hash{String => Object}] fully assembled JSON schema hash
        def call
          schema = validator_schema
          apply_top_level(schema)
          schema[:$defs] = registry_catalog_defs
          schema.fetch(:properties).merge!(overlay)
          schema.fetch(:properties).delete(:dynamic_params_error)
          ecma_patterns(HashUtil.deep_stringify_keys(schema))
        end

        private

        # Ruby whole-string anchors; JSON Schema reads +pattern+ as ECMA-262, which has neither.
        RUBY_ANCHORS = { '\\A' => '^', '\\z' => '$' }.freeze
        # Instance data, not schema keywords: a gsub example's +pattern+ is user text.
        DATA_KEYWORDS = %w[examples default const enum].freeze
        private_constant :RUBY_ANCHORS, :DATA_KEYWORDS

        # Validators keep Ruby's strict +\\A+/+\\z+ (+^+/+$+ match at any line break in Ruby); the export
        # maps them to +^+/+$+, which anchor the whole string in ECMA-262 without the +m+ flag.
        def ecma_patterns(node)
          case node
          when Hash
            node.to_h do |key, value|
              next [key, value] if DATA_KEYWORDS.include?(key)

              [key, key == 'pattern' && value.is_a?(String) ? ecma_pattern(value) : ecma_patterns(value)]
            end
          when Array then node.map { ecma_patterns(_1) }
          else node
          end
        end

        def ecma_pattern(source)
          source.gsub(/(?<!\\)\\[Az]/, RUBY_ANCHORS)
        end

        def validator_schema
          Html2rss::Config::Validator.new.schema.json_schema(loose: true)
        end

        def apply_top_level(schema)
          schema['$schema'] = 'https://json-schema.org/draft/2020-12/schema'
          schema[:anyOf] = [
            { 'required' => ['selectors'] },
            { 'required' => ['auto_source'] }
          ]

          apply_directory_schema!(schema)
          schema.dig(:properties, :channel, :properties, :time_zone)[:description] = TIME_ZONE_DESCRIPTION
          apply_botasaurus_schema!(schema)
          apply_filters_descriptions!(schema)
          apply_registry_schema!(schema)
        end

        def apply_directory_schema!(schema)
          topics = schema.dig(:properties, :directory, :properties, :topics)
          topics[:minItems] = 1 if topics.is_a?(Hash)
        end

        def apply_registry_schema!(schema)
          registry = schema.dig(:properties, :registry, :properties)
          return unless registry.is_a?(Hash)

          pattern = Html2rss::Config::Validator::REGISTRY_ID_JSON_SCHEMA_PATTERN
          registry.fetch(:id)[:pattern] = pattern
          aliases = registry[:aliases]
          return unless aliases.is_a?(Hash)

          validator = Html2rss::Config::Validator
          aliases[:items] = { type: 'string', pattern: validator::REGISTRY_ALIAS_JSON_SCHEMA_PATTERN,
                              maxLength: validator::REGISTRY_ALIAS_MAX_LENGTH }
        end

        TIME_ZONE_DESCRIPTION = 'IANA time zone identifier, e.g. Europe/Berlin; unknown identifiers fail validation.'
        private_constant :TIME_ZONE_DESCRIPTION

        MATCH_RULE = 'Case-insensitive substring, no regex; title or url.'
        private_constant :MATCH_RULE

        def apply_filters_descriptions!(schema)
          filters = schema.dig(:properties, :filters)
          exclude = filters.dig(:properties, :exclude)
          rule = exclude.dig(:items, :properties)
          filters[:description] = "Drops items before the feed is built. #{MATCH_RULE}"
          exclude[:description] = "Items whose extracted title or url contains the string are dropped. #{MATCH_RULE}"
          rule.fetch(:field)[:description] = "Item field to test: title or url. #{MATCH_RULE}"
          rule.fetch(:contains)[:description] = "String to look for in the field. #{MATCH_RULE}"
        end

        def apply_botasaurus_schema!(schema)
          request = schema.dig(:properties, :request, :properties)
          return unless request.is_a?(Hash)

          exported = Html2rss::Config::Validator::BotasaurusRequestExport
                     .new.schema.json_schema(loose: true).except(:$schema)
          exported[:additionalProperties] = false
          exported.fetch(:properties).fetch(:window_size)[:additionalProperties] = false
          request[:botasaurus] = exported
        end

        # Scraper options are splatted into scraper constructors, so the scraper map and each
        # scraper object reject keys the contract does not name.
        def auto_source_schema
          schema = Html2rss::Config::AutoSourceContract.json_schema(loose: true)
          scraper = Html2rss::Config::AutoSourceScraperContract.json_schema(loose: true).except(:$schema)
          scraper[:additionalProperties] = false
          scraper.fetch(:properties).each_value { |options| options[:additionalProperties] = false }
          schema.fetch(:properties)[:scraper] = scraper
          schema.merge(default: HashUtil.deep_stringify_keys(Html2rss::AutoSource::DEFAULT_CONFIG))
        end

        # @return [Hash{Symbol => Hash}] catalog under $defs.post_processors / $defs.extractors
        def registry_catalog_defs
          {
            post_processors: catalog_from_registry(Selectors::PostProcessors::NAME_TO_CLASS) do |name, klass|
              Selectors::SchemaExport.for_post_processor(name:, klass:)
            end,
            extractors: catalog_from_registry(Selectors::Extractors::NAME_TO_CLASS) do |name, klass|
              Selectors::SchemaExport.for_extractor(name:, klass:)
            end
          }
        end

        # @param registry [Hash{Symbol => Class}]
        # @yieldparam name [Symbol]
        # @yieldparam klass [Class]
        # @yieldreturn [Hash] the {Selectors::SchemaExport} fragment for that strategy
        # @return [Hash{String => Hash}]
        def catalog_from_registry(registry)
          registry.keys.sort.to_h do |name|
            [name.to_s, yield(name, registry.fetch(name))]
          end
        end

        # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize, Layout/LineLength
        def overlay
          items_schema = Html2rss::Config::SelectorsValidator::Items.new.schema.json_schema(loose: true)
          items_schema[:required] = Array(items_schema[:required]).reject { |key| key.to_sym == :selector }
          items_schema[:properties][:selector] = items_schema.fetch(:properties).fetch(:selector).merge(
            default: Html2rss::Selectors::DEFAULT_ITEMS_SELECTOR
          )
          items_schema[:properties][:enhance] = items_schema.fetch(:properties).fetch(:enhance).merge(
            description: 'Fills missing title, link, description, date, image and categories from each ' \
                         "item's own markup via Selectors::ItemEnhancer. Explicit selectors win; no extra " \
                         'requests are made.'
          )
          items_schema[:properties][:exclude] = items_schema.fetch(:properties).fetch(:exclude).merge(
            description: 'CSS selector; an item that matches it, or contains a match, is dropped.'
          )
          items_schema[:properties][:pagination] = {
            description: 'Pagination configuration or maximum page count integer.',
            oneOf: [
              { type: 'integer', exclusiveMinimum: 0 },
              {
                type: 'object',
                properties: {
                  strategy: { type: 'string', enum: Html2rss::RequestSession::Pager.strategy_names },
                  max_pages: { type: 'integer', exclusiveMinimum: 0 },
                  selector: { type: 'string' },
                  param: { type: 'string' },
                  start_page: { type: 'integer' },
                  step: { type: 'integer', exclusiveMinimum: 0 },
                  start_offset: { type: 'integer' },
                  increment: { type: 'integer', exclusiveMinimum: 0 },
                  cursor_path: { type: 'string' },
                  next_url_path: { type: 'string' }
                },
                additionalProperties: true
              }
            ]
          }

          selector_schema = Schema.apply_selector_registry_refs!(
            Html2rss::Config::SelectorsValidator::Selector.new.schema.json_schema(loose: true)
          )
          enclosure_schema = Schema.apply_selector_registry_refs!(
            Html2rss::Config::SelectorsValidator::Enclosure.new.schema.json_schema(loose: true)
          )

          {
            strategy: {
              type: 'string',
              not: { type: 'null' }
            },
            headers: {
              type: 'object',
              description: 'HTTP headers applied to every request.',
              additionalProperties: { type: 'string' }
            },
            parameters: {
              type: 'object',
              description: 'Dynamic parameters: each name declares an optional type and default that fill ' \
                           '%<name>s placeholders in channel and headers (override per run with CLI --params).',
              additionalProperties: {
                type: 'object',
                properties: {
                  type: { type: 'string' },
                  default: {}
                }
              }
            },
            stylesheets: {
              type: 'array',
              description: 'Collection of stylesheets to attach to the RSS feed.',
              items: Html2rss::Config::Validator::StylesheetConfig.json_schema(loose: true)
            },
            auto_source: auto_source_schema,
            selectors: {
              type: 'object',
              description: 'Selectors used to extract article attributes.',
              properties: {
                items: items_schema.merge(
                  description: 'Defines the items selector and list-card enhance settings.'
                ),
                enclosure: enclosure_schema.merge(
                  description: 'Describes enclosure extraction settings.'
                ),
                guid: reference_array('List of selector keys used to build the GUID. Each entry must reference a sibling selector key; runtime validation enforces those references.'),
                categories: reference_array('List of selector keys whose values will be used as categories. Each entry must reference a sibling selector key; runtime validation enforces those references.')
              },
              patternProperties: {
                '^(?!items$|enclosure$|guid$|categories$).+$' => selector_schema.merge(
                  description: 'Dynamic selector definition keyed by attribute name.'
                )
              },
              additionalProperties: true
            }
          }
        end

        def reference_array(description)
          {
            type: 'array',
            description:,
            minItems: 1,
            items: {
              type: 'string',
              description: 'Selector key defined elsewhere in this object.'
            }
          }
        end
      end

      ##
      # Wires extractor / post_process to thin oneOf $refs into the registry catalog.
      #
      # @param schema [Hash] dry-schema JSON schema fragment for a selector
      # @return [Hash] same schema with registry $ref wiring applied
      def self.apply_selector_registry_refs!(schema)
        properties = schema.fetch(:properties)
        properties[:extractor] = extractor_wire_schema
        properties[:post_process] = post_process_wire_schema
        schema
      end

      # @return [Hash{Symbol => Object}]
      def self.extractor_wire_schema
        {
          description: 'Extractor used to pull a value from the selected element.',
          oneOf: registry_ref_list('extractors', Selectors::Extractors::NAME_TO_CLASS)
        }
      end

      # @return [Hash{Symbol => Object}]
      def self.post_process_wire_schema
        {
          type: 'array',
          description: 'Ordered transforms applied to the extracted value.',
          items: {
            oneOf: registry_ref_list('post_processors', Selectors::PostProcessors::NAME_TO_CLASS)
          }
        }
      end

      ##
      # @param catalog [String] $defs catalog name (`extractors` or `post_processors`)
      # @param registry [Hash{Symbol => Class}]
      # @return [Array<Hash>] oneOf entries of `{ '$ref' => ... }`
      def self.registry_ref_list(catalog, registry)
        registry.keys.sort.map do |name|
          { '$ref' => "#/$defs/#{catalog}/#{name}" }
        end
      end
    end
  end
end
