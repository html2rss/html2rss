# frozen_string_literal: true

module Html2rss
  module MCP
    module Server
      ##
      # MCP tool registry: typed {Tool} values over public html2rss APIs.
      module Tools # rubocop:disable Metrics/ModuleLength -- declarative registry + substantive handlers
        Tool = Data.define(:name, :title, :description, :input_schema, :annotations, :call)

        ##
        # One published MCP tool. +call+ is a lambda with explicit keyword defaults.
        # +annotations+ is {Contract::ANNOTATIONS_OPEN_WORLD} unless a tool overrides it.
        class Tool # rubocop:disable Lint/EmptyClass -- Data members only; handlers are +call+ lambdas
        end

        # Published MCP tools consumed by {Server.register_tools}.
        TOOLS = [
          Tool.new(
            name: 'scrape',
            title: 'Scrape',
            description: 'One-shot article extraction as JSON Feed items. ' \
                         'Use when you need articles now without a saved config. ' \
                         'strategy "auto" triggers fallback chain (default → botasaurus) for JS-rendered sites. ' \
                         "#{RequestService::PrivateNetworkDenied::POLICY}",
            input_schema: Contract::SCRAPE_INPUT_SCHEMA,
            annotations: Contract::ANNOTATIONS_OPEN_WORLD,
            call: lambda { |url:, strategy: 'auto', limit: AutoSource::DEFAULT_LIMIT, items_selector: nil,
                            resolution_scope: nil, max_pages: nil, **|
              scrape_outcome(url:, strategy:, limit:, items_selector:, resolution_scope:, max_pages:)
            }
          ),
          Tool.new(
            name: 'inspect',
            title: 'Inspect',
            description: 'Diagnostic page analysis (scrapers, SST, segments, final URL, status, ' \
                         'rel=alternate feeds). Use recon for BUILD/DEFER/DROP verdict and native_feed preference.',
            input_schema: Contract::INSPECT_INPUT_SCHEMA,
            annotations: Contract::ANNOTATIONS_OPEN_WORLD,
            call: lambda { |url:, strategy: 'auto', **|
              Outcome.inspect_report(
                report: Curation::Inspect.call(
                  url:, strategy: FeedPipeline::StrategyPlan.coerce(strategy), deep: false
                ),
                botasaurus_configured: RequestService.botasaurus_configured?
              )
            }
          ),
          Tool.new(
            name: 'recon',
            title: 'Recon',
            description: 'Curation verdict and native_feed preference for a URL. ' \
                         'Use after inspect when alternates warrant deeper recon, or when you need BUILD/DEFER/DROP.',
            input_schema: Contract::RECON_INPUT_SCHEMA,
            annotations: Contract::ANNOTATIONS_OPEN_WORLD,
            call: lambda { |url:, strategy: 'auto', **|
              Outcome.recon(result: Html2rss.recon(url, strategy: FeedPipeline::StrategyPlan.coerce(strategy)))
            }
          ),
          Tool.new(
            name: 'batch_scrape',
            title: 'Batch scrape',
            description: 'Scrape multiple URLs in parallel with per-URL error isolation. ' \
                         'Returns structured JSON Feed items and extraction counts.',
            input_schema: Contract::BATCH_SCRAPE_INPUT_SCHEMA,
            annotations: Contract::ANNOTATIONS_OPEN_WORLD,
            call: lambda { |urls:, strategy: 'auto', concurrency: Curation::Batch::DEFAULT_CONCURRENCY, limit: 10,
                            resolution_scope: nil, **|
              Outcome.batch_scrape(
                Curation::Batch.batch_scrape(urls:, strategy: FeedPipeline::StrategyPlan.coerce(strategy),
                                             concurrency:, limit:, resolution_scope:)
              )
            }
          ),
          Tool.new(
            name: 'batch_inspect',
            title: 'Batch inspect',
            description: 'Inspect multiple URLs in parallel with per-URL error isolation. ' \
                         'Returns final redirected URLs, status codes, and rel="alternate" feeds.',
            input_schema: Contract::BATCH_INSPECT_INPUT_SCHEMA,
            annotations: Contract::ANNOTATIONS_OPEN_WORLD,
            call: lambda { |urls:, strategy: 'auto', concurrency: Curation::Batch::DEFAULT_CONCURRENCY, **|
              Outcome.batch_inspect(
                Curation::Batch.batch_inspect(urls:, strategy: FeedPipeline::StrategyPlan.coerce(strategy),
                                              concurrency:),
                botasaurus_configured: RequestService.botasaurus_configured?
              )
            }
          ),
          Tool.new(
            name: 'batch_recon',
            title: 'Batch recon',
            description: 'Run recon across multiple URLs in parallel with per-URL error isolation. ' \
                         'Returns verdict, native_feed, and surface classification per URL.',
            input_schema: Contract::BATCH_RECON_INPUT_SCHEMA,
            annotations: Contract::ANNOTATIONS_OPEN_WORLD,
            call: lambda { |urls:, strategy: 'auto', concurrency: Curation::Batch::DEFAULT_CONCURRENCY, **|
              Outcome.batch_recon(
                Curation::Batch.batch_recon(urls:, strategy: FeedPipeline::StrategyPlan.coerce(strategy), concurrency:)
              )
            }
          ),
          Tool.new(
            name: 'capture',
            title: 'Capture',
            description: 'Derive a reusable html2rss feed config from a URL. ' \
                         'Use when the goal is a durable YAML (then test → apply). ' \
                         'Returns YAML inside payload.yaml (same serializer as CLI capture). ' \
                         'The YAML carries registry.id; pass id to override the id ' \
                         '(a URL query string is dropped from the default) and directory: true for ' \
                         'directory.title, directory.topics and directory.summary (html2rss-configs catalog feeds). ' \
                         'Draft only — catalog feeds still need explicit title/url; ' \
                         'enhance defaults to true: the YAML has only an items selector, ' \
                         'and enhance fills title and url. ' \
                         'Full schema options live in resource html2rss://schema.',
            input_schema: Contract::CAPTURE_INPUT_SCHEMA,
            annotations: Contract::ANNOTATIONS_OPEN_WORLD,
            call: lambda { |url:, strategy: 'auto', **options|
              # the input schema is the allowlist: it keeps local_file_path (and any file access) out of MCP
              capture_outcome(url:, strategy:, **options.slice(*Contract::CAPTURE_INPUT_SCHEMA[:properties].keys))
            }
          ),
          Tool.new(
            name: 'validate',
            title: 'Validate',
            description: 'Validate a feed config hash XOR yaml string against the html2rss JSON schema. ' \
                         'Call before test. Failures return isError with payload.issues. ' \
                         'Full schema lives in resource html2rss://schema.',
            input_schema: Contract::CONFIG_XOR_SCHEMA,
            annotations: Contract::ANNOTATIONS_VALIDATE,
            call: lambda { |config: nil, yaml: nil, **|
              Outcome.validate(report: Html2rss::Config.validate(ConfigArgument.parse(config:, yaml:).config))
            }
          ),
          Tool.new(
            name: 'test',
            title: 'Test',
            description: 'Validate schema and execute live extraction (asserting >= min_items items). ' \
                         'Call after capture or validate; on success next_step is apply. ' \
                         'Returns test summary in payload with sample items, timing, failure_kind, ' \
                         'and quality_report (warnings for duplicate URLs, junk titles, native feed; ' \
                         'suggestions maps a warning code to a config patch that clears it). ' \
                         'Set strict_quality to fail on duplicate URLs, >50% junk titles, or short titles. ' \
                         'compare_enhance reports enhance on vs off: non-empty keys added, real descriptions ' \
                         '(not blank or equal to the title), guids_changed and items_added.',
            input_schema: Contract::TEST_INPUT_SCHEMA,
            annotations: Contract::ANNOTATIONS_OPEN_WORLD,
            call: lambda { |config: nil, yaml: nil, min_items: 1, strict_quality: false,
                              compare_enhance: false, **kwargs|
              feed_config = ConfigArgument.parse(config:, yaml:).config
              test_args = { min_items:, strict_quality:, compare_enhance: }
              test_args[:strategy] = FeedPipeline::StrategyPlan.coerce(kwargs[:strategy]) if kwargs.key?(:strategy)
              Outcome.test(Html2rss.test(feed_config, **test_args))
            }
          ),
          Tool.new(
            name: 'apply',
            title: 'Apply',
            description: 'Apply a validated feed config (hash XOR yaml) and return RSS XML in payload.rss. ' \
                         'isError when the feed has zero items (ship gate). payload.item_count is RSS item count. ' \
                         'channel.url comes from the config; url is only a fallback when the config has none. ' \
                         'Use after test succeeds. save: true keeps the config of a non-empty feed in the ' \
                         'local feeds directory for your own instance, not for html2rss-configs contributions ' \
                         '(needs HTML2RSS_FEEDS_DIR on the MCP process); payload.saved names it. ' \
                         "id defaults to #{FeedsDirectory::FeedId::DEFAULT_RULE}; force replaces an existing id.",
            input_schema: Contract::APPLY_INPUT_SCHEMA,
            annotations: Contract::ANNOTATIONS_WRITE,
            call: lambda { |url: nil, config: nil, yaml: nil, **options|
              apply_outcome(url:, config:, yaml:, **options.slice(:save, :id, :force))
            }
          ),
          Tool.new(
            name: 'feeds',
            title: 'Feeds',
            description: 'List the feeds saved with apply save: true (payload.feeds: id, url, title, saved_at, ' \
                         'digest) in a local feeds directory for your own instance, not for html2rss-configs ' \
                         'contributions. isError when HTML2RSS_FEEDS_DIR is unset on the MCP process.',
            input_schema: Contract::FEEDS_INPUT_SCHEMA,
            annotations: Contract::ANNOTATIONS_FEEDS,
            call: ->(**) { Outcome.feeds(entries: Html2rss.feeds) }
          ),
          Tool.new(
            name: 'remove',
            title: 'Remove',
            description: 'Remove a saved feed by id (payload.removed) from the local feeds directory for your own ' \
                         'instance, not for html2rss-configs contributions. isError for an unknown id or when ' \
                         'HTML2RSS_FEEDS_DIR is unset on the MCP process.',
            input_schema: Contract::REMOVE_INPUT_SCHEMA,
            annotations: Contract::ANNOTATIONS_REMOVE,
            call: ->(id:, **) { Outcome.remove(entry: Html2rss.remove(id)) }
          )
        ].freeze

        class << self
          ##
          # @api private
          # @param url [String]
          # @param strategy [String, Symbol]
          # @param limit [Integer]
          # @option options [String, nil] :items_selector
          # @option options [String, nil] :resolution_scope +section+ or +site+
          # @option options [Integer, nil] :max_pages rel=next pages to read, first included
          # @return [Outcome]
          def scrape_outcome(url:, strategy: 'auto', limit: AutoSource::DEFAULT_LIMIT, **)
            plan = FeedPipeline::StrategyPlan.coerce(strategy)
            wire = Curation::Batch.scrape_wire(url:, strategy: plan, limit:, **)
            Outcome.scrape(
              items: wire[:items],
              requested_strategy: wire[:strategy],
              channel_title: wire[:channel_title],
              **wire.slice(:admission_drops, :scrape_url, :entry_resolution, :pages_read, :max_pages, :limit),
              botasaurus_configured: RequestService.botasaurus_configured?
            )
          end

          ##
          # @api private
          # @param url [String]
          # @param strategy [String, Symbol]
          # @option options [Object] :topics the {Html2rss::Curation::Capture.build} keywords
          # @return [Outcome]
          def capture_outcome(url:, strategy: 'auto', **options)
            plan = FeedPipeline::StrategyPlan.coerce(strategy)
            result = Html2rss::Curation::Capture.build(url, strategy: plan, **options)
            Outcome.capture(result:, requested_strategy: plan, id_supplied: !options[:id].nil?,
                            **options.slice(:max_pages, :limit))
          end

          ##
          # @api private
          # @param result [Html2rss::Curation::Apply::Result]
          # @return [Hash, nil] the saved entry wire hash with its +path+ relative to the feeds directory (never an
          #   absolute server path)
          def saved_wire(result) = result.saved&.then { _1.to_h.merge(path: _1.path) }

          ##
          # @api private
          # @param feed_config [Hash]
          # @param url [String, nil]
          # @return [Hash] the config with +channel.url+ set
          # @raise [Contract::InvalidArgumentsError] when neither the config nor +url+ carries one
          def with_channel_url(feed_config, url)
            feed_config[:channel] ||= {}
            feed_config[:channel][:url] ||= url
            return feed_config if feed_config[:channel][:url]

            raise Contract::InvalidArgumentsError, 'apply needs channel.url in the config or a url argument'
          end

          ##
          # @api private
          # @param url [String, nil] fallback for +channel.url+ when the config has none
          # @param config [Hash, nil]
          # @param yaml [String, nil]
          # @option save_options [Boolean] :save keep the config in the local feeds directory
          # @option save_options [String] :id feed id
          # @option save_options [Boolean] :force replace an existing feed id
          # @return [Outcome]
          def apply_outcome(url: nil, config: nil, yaml: nil, **save_options)
            feed_config = with_channel_url(ConfigArgument.parse(config:, yaml:).config, url)
            result = Html2rss.apply(feed_config, **save_options)
            Outcome.apply(rss: result.to_rss.to_s, item_count: result.item_count, empty: result.empty?,
                          quality_report: result.quality_report.to_h, saved: saved_wire(result))
          end
        end
      end
    end
  end
end
