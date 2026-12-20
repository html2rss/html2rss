# frozen_string_literal: true

require 'digest'

module Html2rss
  module MCP
    ##
    # Published MCP contract: strategy enum, input/output schemas, listing
    # annotations, and the single compact JSON envelope response.
    module Contract # rubocop:disable Metrics/ModuleLength -- published listing constants stay co-located
      # Published MCP request strategies (excludes +local_file+).
      STRATEGIES = %w[auto default httpx botasaurus].freeze
      # Accepted migration strategies retained for backwards compatibility.
      MIGRATION_STRATEGIES = RequestService::MIGRATION_REPLACEMENTS.keys.map(&:to_s).freeze
      # Complete set of strategies accepted by {.assert_published_request!}.
      ALL_ACCEPTED_STRATEGIES = (STRATEGIES + MIGRATION_STRATEGIES).freeze

      # Bump when tool names, required inputs, or envelope semantics change (independent of gem +VERSION+).
      MCP_CONTRACT_VERSION = 16
      public_constant :MCP_CONTRACT_VERSION

      # Raised when apply/validate config uses an unpublished MCP request adapter.
      class UnpublishedRequestError < Html2rss::InvalidOption; end

      # Raised when tool arguments miss a required key or break the published input schema.
      class InvalidArgumentsError < Html2rss::InvalidOption; end

      # JSON Schema property for a source page URL.
      URL_PROPERTY = {
        type: 'string',
        format: 'uri',
        description: 'Source page URL'
      }.freeze

      # JSON Schema property for scrape/capture +strategy+.
      STRATEGY_PROPERTY = {
        type: 'string',
        enum: STRATEGIES,
        default: 'auto',
        description: 'Request strategy (auto runs default → botasaurus fallback chain)'
      }.freeze

      # JSON Schema property for inspect +strategy+ (auto stays on default).
      INSPECT_STRATEGY_PROPERTY = STRATEGY_PROPERTY.merge(
        description: 'Request strategy (auto uses default for cheap diagnostics; pin botasaurus when needed)'
      ).freeze

      # JSON Schema properties for the config/yaml XOR pair. Exclusivity is enforced by
      # {ConfigArgument.parse}, not the schema: Anthropic rejects a top-level +oneOf+, +anyOf+ or +allOf+ in
      # tool +input_schema+. The guard spec also bans top-level +not+ and +enum+ as a conservative choice,
      # not as a documented Anthropic rule.
      CONFIG_XOR_PROPERTIES = {
        config: {
          type: 'object',
          description: 'Feed configuration hash with channel and selectors (exactly one of config or yaml)'
        }.freeze,
        yaml: {
          type: 'string',
          pattern: '\\S',
          description: 'Feed configuration YAML string (exactly one of config or yaml)'
        }.freeze
      }.freeze

      # Input schema for +validate+ (config XOR yaml).
      CONFIG_XOR_SCHEMA = {
        type: 'object',
        properties: CONFIG_XOR_PROPERTIES
      }.freeze

      # JSON Schema property for the feeds directory feed id (+apply+ with +save+, and +remove+).
      FEED_ID_PROPERTY = {
        type: 'string',
        pattern: Config::Validator::REGISTRY_ID_JSON_SCHEMA_PATTERN,
        description: 'Feed id in the local feeds directory, e.g. example.com/news'
      }.freeze

      # Input schema for +apply+ (config XOR yaml, optional +channel.url+ fallback URL, optional feeds directory save).
      APPLY_INPUT_SCHEMA = {
        type: 'object',
        properties: {
          url: URL_PROPERTY.merge(description: 'Fallback for channel.url when the config has none'),
          **CONFIG_XOR_PROPERTIES,
          save: { type: 'boolean', default: false,
                  description: 'Keep the config in the local feeds directory (needs HTML2RSS_FEEDS_DIR)' },
          id: FEED_ID_PROPERTY.merge(description: "Feed id when saving (default: #{FeedsDirectory::FeedId::DEFAULT_RULE})"),
          force: { type: 'boolean', default: false, description: 'Replace an existing saved feed with this id' }
        }.freeze
      }.freeze

      # Input schema for +feeds+ (no arguments).
      FEEDS_INPUT_SCHEMA = { type: 'object', properties: {}.freeze }.freeze

      # Input schema for +remove+.
      REMOVE_INPUT_SCHEMA = {
        type: 'object', properties: { id: FEED_ID_PROPERTY }.freeze, required: %w[id]
      }.freeze

      # Input schema for +test+.
      TEST_INPUT_SCHEMA = {
        type: 'object',
        properties: {
          **CONFIG_XOR_PROPERTIES,
          min_items: { type: 'integer', description: 'Minimum required items (default: 1)', default: 1 },
          strict_quality: {
            type: 'boolean',
            description: 'Fail when ship-quality audit thresholds are exceeded (default: false)',
            default: false
          },
          compare_enhance: {
            type: 'boolean',
            description: 'Diagnostic: compare extraction with enhance on vs off on cached HTML (default: false)',
            default: false
          },
          strategy: STRATEGY_PROPERTY
        }.freeze
      }.freeze

      # Optional entry-resolution reach shared by +scrape+ and +batch_scrape+.
      RESOLUTION_SCOPE_PROPERTY = {
        type: 'string', enum: %w[section site],
        description: 'How far entry resolution may leave the requested URL: section (default) stays at or below ' \
                     'its path, site allows any page of the same site'
      }.freeze

      # JSON Schema property for the +max_pages+ tool input.
      MAX_PAGES_PROPERTY = {
        type: 'integer', minimum: 1,
        description: 'rel=next pages to read, first included (default 2, 1 turns it off); reaches items beyond page 1'
      }.freeze

      # +max_pages+ for +capture+, which reads page 1 only unless asked for more.
      CAPTURE_MAX_PAGES_PROPERTY = MAX_PAGES_PROPERTY.merge(
        description: 'rel=next pages to read, first included (default 1; scrape and saved feeds: 2); ' \
                     'reaches items beyond page 1'
      ).freeze

      # Input schema for +scrape+.
      SCRAPE_INPUT_SCHEMA = {
        type: 'object',
        properties: {
          url: URL_PROPERTY,
          strategy: STRATEGY_PROPERTY,
          limit: { type: 'integer', minimum: 1, default: AutoSource::DEFAULT_LIMIT,
                   description: "Max articles to keep (default #{AutoSource::DEFAULT_LIMIT})" },
          max_pages: MAX_PAGES_PROPERTY,
          items_selector: { type: 'string', description: 'Optional CSS selector hint for items' },
          resolution_scope: RESOLUTION_SCOPE_PROPERTY
        }.freeze,
        required: %w[url]
      }.freeze

      # Input schema for +inspect+.
      INSPECT_INPUT_SCHEMA = {
        type: 'object',
        properties: { url: URL_PROPERTY, strategy: INSPECT_STRATEGY_PROPERTY }.freeze,
        required: %w[url]
      }.freeze

      # Input schema for +recon+.
      RECON_INPUT_SCHEMA = INSPECT_INPUT_SCHEMA

      # Input schema for +capture+.
      CAPTURE_INPUT_SCHEMA = {
        type: 'object',
        properties: {
          url: URL_PROPERTY,
          strategy: STRATEGY_PROPERTY,
          items_selector: { type: 'string', description: 'Optional CSS selector hint for items' },
          force: { type: 'boolean', description: 'Bypass native feed check', default: false },
          topics: {
            type: 'array',
            items: { type: 'string' },
            description: 'Directory topics override'
          }.freeze,
          title: { type: 'string', description: 'Channel title override' },
          summary: { type: 'string', description: 'Directory summary override' },
          id: FEED_ID_PROPERTY.merge(description: 'registry.id override (default: URL host and path, query dropped)'),
          directory: { type: 'boolean', default: false,
                       description: 'Add directory.title, topics and summary (for html2rss-configs)' },
          enhance: { type: 'boolean', description: 'Force enhance on or off' },
          limit: { type: 'integer', minimum: 1, description: 'Max articles to keep' },
          max_pages: CAPTURE_MAX_PAGES_PROPERTY,
          max_redirects: { type: 'integer', minimum: 0, description: 'Optional redirect limit override' },
          max_requests: { type: 'integer', minimum: 1, description: 'Optional request budget override' }
        }.freeze,
        required: %w[url]
      }.freeze

      ##
      # Shared JSON Schema for batch URL tools (+batch_scrape+, +batch_inspect+, +batch_recon+).
      #
      # @param urls_description [String] description for the +urls+ array property
      # @param strategy_property [Hash] strategy JSON Schema property
      # @param extra_properties [Hash] additional tool-specific properties (e.g. +limit+ on scrape)
      # @return [Hash]
      def self.batch_urls_input_schema(urls_description:, strategy_property:, extra_properties: {}) # rubocop:disable Metrics/MethodLength
        {
          type: 'object',
          properties: {
            urls: {
              type: 'array',
              items: URL_PROPERTY,
              minItems: 1,
              maxItems: 25,
              description: urls_description
            }.freeze,
            strategy: strategy_property,
            concurrency: {
              type: 'integer',
              minimum: 1,
              maximum: 10,
              description: 'Max parallel worker threads (1..10, default: 5)',
              default: 5
            },
            **extra_properties
          }.freeze,
          required: %w[urls]
        }
      end

      # Input schema for +batch_scrape+.
      BATCH_SCRAPE_INPUT_SCHEMA = batch_urls_input_schema(
        urls_description: 'List of page URLs to scrape (1..25)',
        strategy_property: STRATEGY_PROPERTY,
        extra_properties: {
          limit: { type: 'integer', minimum: 1, description: 'Max articles per URL to keep (default 10)', default: 10 },
          resolution_scope: RESOLUTION_SCOPE_PROPERTY
        }
      ).freeze

      # Input schema for +batch_inspect+.
      BATCH_INSPECT_INPUT_SCHEMA = batch_urls_input_schema(
        urls_description: 'List of page URLs to inspect (1..25)',
        strategy_property: INSPECT_STRATEGY_PROPERTY
      ).freeze

      # Input schema for +batch_recon+.
      BATCH_RECON_INPUT_SCHEMA = BATCH_INSPECT_INPUT_SCHEMA

      # Tool annotations for open-world read-only tools.
      ANNOTATIONS_OPEN_WORLD = {
        read_only_hint: true,
        destructive_hint: false,
        idempotent_hint: true,
        open_world_hint: true
      }.freeze

      # Tool annotations for +validate+ (closed world).
      ANNOTATIONS_VALIDATE = ANNOTATIONS_OPEN_WORLD.merge(open_world_hint: false).freeze

      # Tool annotations for +apply+: it writes the feeds directory when +save+ is set.
      ANNOTATIONS_WRITE = ANNOTATIONS_OPEN_WORLD.merge(read_only_hint: false, idempotent_hint: false).freeze

      # Tool annotations for +feeds+ (local read, closed world).
      ANNOTATIONS_FEEDS = ANNOTATIONS_VALIDATE

      # Tool annotations for +remove+ (local destructive write).
      ANNOTATIONS_REMOVE = ANNOTATIONS_VALIDATE.merge(read_only_hint: false, destructive_hint: true).freeze

      # @api private
      CATALOG_ENTRY_LINE = lambda do |entry|
        schema = entry.input_schema
        required = Array(schema[:required]).sort.join(',')
        [entry.name, required].reject(&:empty?).join(':')
      end.freeze

      class << self
        ##
        # Canonical MCP tool names in alphabetical order (same set as +tools/list+).
        #
        # @return [Array<String>]
        def catalog_tools
          Server::Tools::TOOLS.map(&:name).sort
        end

        ##
        # Tools that take a config (the config/yaml pair), so a failed one is repaired by +validate+.
        #
        # @return [Array<String>]
        def config_tools
          config_keys = CONFIG_XOR_PROPERTIES.keys
          Server::Tools::TOOLS.select { |tool| (config_keys - tool.input_schema[:properties].keys).empty? }
                              .map(&:name).sort
        end

        ##
        # Stable fingerprint of published tools, and required keys.
        # Clients compare against a cached +tools/list+ to detect stale catalogs.
        # Bump {MCP_CONTRACT_VERSION} for envelope or breaking wire semantics only.
        #
        # @return [String] 16-char hex digest prefix
        def catalog_fingerprint
          lines = Server::Tools::TOOLS.sort_by(&:name).map(&CATALOG_ENTRY_LINE)
          Digest::SHA256.hexdigest(lines.join("\n")).slice(0, 16)
        end

        ##
        # Envelope JSON Schema. Built lazily so Zeitwerk can load Contract before Outcome.
        #
        # @return [Hash]
        def output_schema # rubocop:disable Metrics/MethodLength -- schema document is one hash
          {
            type: 'object',
            additionalProperties: false,
            required: %w[ok next_step guidance payload],
            properties: {
              ok: { type: 'boolean' },
              next_step: { type: 'string', enum: Outcome::NextStep::ALL.keys.map(&:to_s) },
              guidance: { type: 'string' },
              payload: { type: 'object' },
              cache: {
                type: 'object',
                description: 'Present when part of this result came from the response cache instead of the live page',
                additionalProperties: false,
                required: %w[hits max_age_seconds],
                properties: { hits: { type: 'integer' }, max_age_seconds: { type: 'integer' } }
              }
            }
          }
        end

        ##
        # One envelope Hash, one compact JSON body, no +_meta+.
        #
        # @param outcome [Outcome]
        # @param cache_ages [Array<Integer>] ages in seconds of cached page fetches behind this result
        # @return [::MCP::Tool::Response]
        def response(outcome, cache_ages: [])
          wire = outcome.to_h
          wire[:cache] = { hits: cache_ages.size, max_age_seconds: cache_ages.max } unless cache_ages.empty?
          ::MCP::Tool::Response.new(
            [{ type: 'text', text: JSON.generate(wire) }],
            error: !outcome.ok,
            structured_content: wire
          )
        end

        ##
        # Rejects unpublished MCP request adapters so apply/validate cannot
        # +File.read+ arbitrary paths. CLI and Config still allow +local_file+.
        #
        # @param config [Hash]
        # @return [void]
        # @raise [UnpublishedRequestError] when +strategy+ is outside {STRATEGIES}
        #   or +request.local_file_path+ is present
        def assert_published_request!(config)
          strategy = config[:strategy]
          unless strategy.nil? || ALL_ACCEPTED_STRATEGIES.include?(strategy.to_s)
            raise UnpublishedRequestError,
                  "MCP does not accept strategy #{strategy} (published: #{STRATEGIES.join(', ')})"
          end
          return unless config.dig(:request, :local_file_path)

          raise UnpublishedRequestError, 'MCP does not accept request.local_file_path'
        end
      end
    end
  end
end
