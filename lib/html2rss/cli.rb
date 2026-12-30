# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'stringio'
require 'thor'

module Html2rss
  ##
  # The Html2rss command line interface.
  class CLI < Thor # rubocop:disable Metrics/ClassLength
    include ErrorReporting
    extend ErrorReporting::Start

    check_unknown_options!

    map 'feed' => 'apply'
    map 'auto' => 'scrape'
    map %w[--version -v] => :version

    class_option :quiet, aliases: '-q', type: :boolean, desc: 'Log errors only (test and validate: print failures only)'
    class_option :verbose, type: :boolean, desc: 'Log debug diagnostics to stderr'

    # Supported CLI strategy names.
    STRATEGY_OPTION_ENUM = Html2rss::FeedPipeline::StrategyPlan.accepted_names.map(&:to_s).freeze
    # Ship-gate failure for +apply+ on a feed with zero items.
    EMPTY_FEED_MESSAGE = 'Feed has no items; nothing printed. Run `html2rss test` to diagnose.'
    # CLI strategy option description text.
    STRATEGY_OPTION_DESC =
      'Optional request strategy (defaults to auto; ' \
      "auto tries #{Html2rss::FeedPipeline::AutoStrategy::CHAIN.join(' -> ')})".freeze

    # CLI +--max-redirects+ description text.
    MAX_REDIRECTS_OPTION_DESC = 'Max redirects per request, HTTP and meta refresh together ' \
                                "(default #{RequestService::Policy::DEFAULTS[:max_redirects]})".freeze

    # CLI `--json` description for commands that also take `--format json`.
    JSON_OPTION_DESC = 'Output as JSON (same as --format json)'

    # CLI `--file` description for inspect/recon candidate lists.
    RECON_FILE_DESC = 'Candidate list file (one URL or slug\turl per line)'

    # Arguments after a command name that show its help instead of running it.
    HELP_FLAGS = %w[--help -h].freeze

    # The global --quiet and --verbose switches in every spelling Thor accepts for a boolean.
    GLOBAL_SWITCH = /\A(?:-q|--(?:no-|skip-)?(?:quiet|verbose)(?:=\w*)?)\z/

    ReconTargets = Data.define(:urls, :batch)

    # Recon/inspect targets; +payload+ is the list for batch targets, else its only entry.
    class ReconTargets
      # @param results [Array]
      # @return [Array, Object] the list for batch targets, else its only entry
      def payload(results) = batch ? results : results.first
    end

    class << self
      protected

      # Shows a command's help for +<command> --help+ or +-h+, and appends a help hint to Thor's
      # usage errors (unknown command or switch, bad or missing argument).
      # @param meth [String, nil]
      # @param given_args [Array<String>]
      # @param given_opts [Array<String>, nil]
      # @param config [Hash]
      # @return [void]
      # @raise [ErrorReporting::UsageError] the usage error message followed by the hint
      def dispatch(meth, given_args, given_opts, config)
        return super if meth # Thor's invoke names the command; given_args are its arguments only

        given_args = command_first(given_args)
        name = command_name(given_args)
        return super(nil, given_args.grep_v(GLOBAL_SWITCH), nil, config) if name == 'help' # help in full

        return super('help', [name], nil, config) if name && given_args.take_while { _1 != '--' }.intersect?(HELP_FLAGS)

        super
      rescue *ErrorReporting::USAGE_ERRORS => error
        raise ErrorReporting::UsageError, ErrorReporting.with_usage_hint(error, (name unless name == 'help'))
      end

      private

      # Moves global switches written before the command name (+html2rss -q feeds+) behind it, where
      # the command parses them; Thor would otherwise take a leading switch as a request for help.
      # Any other leading switch stays on Thor's unknown-switch path.
      # @raise [Thor::UnknownArgumentError] when no command name follows the switches
      def command_first(args)
        switches = args.take_while { GLOBAL_SWITCH.match?(_1) }
        return args if switches.empty?

        rest = args.drop(switches.size)
        raise Thor::UnknownArgumentError.new([], switches) unless retrieve_command_name(rest.dup)

        [rest.first, *switches, *rest.drop(1)]
      end

      # The command the line names (+help+ when it names none), resolving aliases and unambiguous
      # prefixes as Thor does.
      # @raise [Thor::AmbiguousCommandError] for a prefix of several commands
      def command_name(args)
        name = normalize_command_name(retrieve_command_name(args.dup))
        name if all_commands.key?(name)
      end
    end

    # Shared Thor options for inspect/recon URL targets.
    def self.probe_target_options
      method_option :strategy, type: :string, desc: STRATEGY_OPTION_DESC, enum: STRATEGY_OPTION_ENUM
      method_option :file, type: :string, desc: RECON_FILE_DESC
    end

    # Shared Thor request/transport options for feed-producing commands.
    def self.feed_transport_options
      method_option :strategy, type: :string, desc: STRATEGY_OPTION_DESC, enum: STRATEGY_OPTION_ENUM
      method_option :max_redirects, type: :numeric, desc: MAX_REDIRECTS_OPTION_DESC
      method_option :max_requests, type: :numeric, desc: 'Max request budget'
      method_option :input, type: :string, desc: 'Local HTML file path'
    end

    # Shared Thor output options for apply/scrape.
    def self.feed_emit_options
      method_option :format, type: :string, enum: %w[rss jsonfeed], default: 'rss'
      method_option :explain, type: :boolean, desc: 'Print status JSON to stderr', default: false
    end

    probe_target_options
    desc 'inspect [TARGET]', 'Fetch diagnostics for a URL (final URL, status, alternates, surface)'
    long_desc <<~DESC, wrap: false
      Fetch diagnostics for a URL (final URL, status, alternates, surface).
      TARGET is a URL. For a candidate list (one URL or slug<TAB>url per line), pass --file PATH;
      read it from stdin with -- - (after every option) or --file /dev/stdin.

      Examples:
        $ html2rss inspect https://example.com/blog
        $ html2rss inspect https://example.com/blog --json
        $ html2rss inspect --json -- - < candidates.txt
        $ html2rss inspect --file /dev/stdin < candidates.txt
    DESC
    method_option :format, type: :string, enum: %w[text json], default: 'text'
    method_option :json, type: :boolean, default: false, desc: JSON_OPTION_DESC
    method_option :deep, type: :boolean, default: false,
                         desc: 'Single Botasaurus diagnostic hop when BOTASAURUS_SCRAPER_URL is set'
    # @param target [String, nil] URL, file, or '-' for stdin
    # @return [void]
    def inspect(target = nil) # rubocop:disable Metrics/AbcSize
      with_recon_targets(target) do |targets|
        results = if targets.batch
                    Html2rss.batch_inspect(targets.urls, strategy: current_strategy).results
                  else
                    [Html2rss.inspect(targets.urls.first, strategy: current_strategy, deep: options[:deep]).to_wire_h]
                  end
        json_mode? ? Render.json(targets.payload(results)) : Render.inspect_cards(results)
      end
    end

    probe_target_options
    desc 'recon [TARGET]', 'Probe a URL or candidate list for redirect chains, native feeds, and surface readiness'
    long_desc <<~DESC, wrap: false
      Probe a URL or candidate list for redirect chains, native feeds, and surface readiness.
      TARGET is a URL. For a candidate list, pass --file PATH; read it from stdin with -- - (after every
      option) or --file /dev/stdin. Exit 3 means DEFER and exit 1 DROP for a single URL.

      Examples:
        $ html2rss recon https://example.com/blog
        $ html2rss recon https://example.com/blog --json
        $ html2rss recon --file candidates.txt --format tsv
        $ html2rss recon --verdict BUILD --url-only -- - < candidates.txt
        $ html2rss recon --file /dev/stdin --format tsv < candidates.txt
    DESC
    method_option :cache_dir, type: :string, desc: 'Directory to cache raw HTML snapshots'
    method_option :verdict, type: :string, desc: 'Filter batch output by verdict (BUILD, DEFER, DROP)'
    method_option :url_only, type: :boolean, desc: 'Emit only URLs matching verdict (for pipe chaining)', default: false
    method_option :format, type: :string, enum: %w[text json tsv], default: 'text'
    method_option :json, type: :boolean, default: false, desc: JSON_OPTION_DESC
    # @param target [String, nil] URL, file, or '-' for stdin
    # @return [void]
    def recon(target = nil) # rubocop:disable Metrics/MethodLength, Metrics/AbcSize
      with_recon_targets(target) do |targets|
        verdict = recon_verdict_filter
        results = Html2rss::Curation::Recon.batch(
          targets.urls,
          strategy: current_strategy,
          cache_dir: options[:cache_dir]
        )
        filtered = verdict ? results.select { _1.verdict == verdict } : results
        assert_recon_verdict_match!(filtered, results) unless targets.batch

        render_recon(filtered, targets)

        return if targets.batch || filtered.empty?

        exit(3) if filtered.first.defer?
        exit(1) if filtered.first.drop?
      end
    end

    feed_transport_options
    desc 'capture [TARGET]', 'Analyze a URL or HTML and output a curated YAML feed config'
    long_desc <<~DESC, wrap: false
      Analyze a URL or HTML and output a curated YAML feed config (to stdout unless --write or --output-dir).

      Examples:
        $ html2rss capture https://example.com/blog
        $ html2rss capture https://example.com/blog --write example.yml
        $ html2rss capture https://example.com/blog --input page.html --items-selector article
    DESC
    method_option :items_selector, type: :string, desc: 'CSS selector hint for items'
    method_option :output_dir, aliases: '-o', type: :string,
                               desc: 'Base directory to write <domain>/index.yml'
    method_option :write, aliases: '-w', type: :string, desc: 'Specific file path to write YAML to'
    method_option :topics, aliases: '-t', type: :string, desc: 'Comma-separated directory topics'
    method_option :title, type: :string, desc: 'Directory and channel title override'
    method_option :summary, type: :string, desc: 'Directory summary override'
    method_option :enhance, type: :boolean, desc: 'Force enhance: true on items selector'
    method_option :id, type: :string, desc: 'registry.id override (default: URL host and path, query dropped)'
    method_option :directory, type: :boolean,
                              desc: 'Add directory.title, topics and summary (for html2rss-configs)', default: false
    method_option :force, type: :boolean, desc: 'Bypass native feed check', default: false
    method_option :limit, type: :numeric, desc: 'Article limit (default: 50)'
    method_option :max_pages, type: :numeric,
                              desc: 'rel=next pages to read, first included (default: 1; scrape and saved feeds: 2)'
    method_option :explain, type: :boolean, desc: 'Print capture diagnostics to stderr', default: false
    # @param target [String, nil] URL or local HTML file
    # @return [void]
    def capture(target = nil) # rubocop:disable Metrics/AbcSize
      strategy, local_file_path, url = prepare_auto_inputs(target, options[:input])
      topics = options[:topics]&.split(',')&.map(&:strip)

      result = Html2rss::Curation::Capture.build(url, strategy:, local_file_path:, topics:, **capture_options)

      if result.native_feed? && !options[:force]
        $stderr.puts "First-party RSS/Atom/RDF feed detected at #{result.native_feed}. Use --force to capture anyway." # rubocop:disable Style/StderrPuts
        exit(3)
      end

      explain_json!(capture_explain_payload(result)) if options[:explain]
      handle_capture_output(result, url)
    end

    desc 'test [CONFIG_INPUT] [feed_name]', 'Validate schema AND execute live extraction (fails on 0 items)'
    long_desc <<~DESC, wrap: false
      Validate schema AND execute live extraction (fails on 0 items).
      CONFIG_INPUT is a YAML file or YAML text; without it, test reads stdin (name stdin as -- -, after
      every option, to pass a feed_name). Piped from stdin, a passing config is echoed to stdout so test
      can sit in a pipeline.

      Examples:
        $ html2rss test example.yml
        $ html2rss test example.yml --json --min-items 5
        $ html2rss capture https://example.com/blog | html2rss test | html2rss apply
        $ html2rss test --json -- - my_feed < feeds.yml
    DESC
    method_option :params, type: :hash, default: {}
    method_option :min_items, type: :numeric, default: 1, desc: 'Minimum required articles to pass'
    method_option :strict_quality, type: :boolean, default: false,
                                   desc: 'Fail when ship-quality audit thresholds are exceeded'
    method_option :compare_enhance, type: :boolean, default: false,
                                    desc: 'Compare extraction with enhance on vs off (diagnostic only)'
    method_option :strategy, type: :string, desc: STRATEGY_OPTION_DESC, enum: STRATEGY_OPTION_ENUM
    method_option :json, type: :boolean, desc: 'Output test outcome as JSON', default: false
    method_option :xml, type: :boolean, desc: 'Dump RSS XML alongside summary', default: false
    method_option :quiet, aliases: '-q', type: :boolean, default: false, desc: 'Print failures only'
    # @param config_input [String, nil] YAML file path, content, or '-' for stdin
    # @param feed_name [String, nil] optional feed name
    # @return [void]
    def test(config_input = nil, feed_name = nil) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength, Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      raw_content, input_source = read_config_input(config_input)
      result = Html2rss.test(
        raw_content,
        feed_name,
        params: options[:params] || {},
        strategy: options[:strategy],
        **options.to_h.transform_keys(&:to_sym).slice(:min_items, :strict_quality, :compare_enhance)
      )

      if json_mode?
        puts JSON.pretty_generate(result.to_h)
      elsif options[:quiet]
        $stderr.puts(result.error_message) unless result.success # rubocop:disable Style/StderrPuts
      elsif input_source == 'stdin' && !$stdout.tty? && !options[:xml]
        # Piped filter: echo config to stdout on success, write failure to stderr
        if result.success
          puts raw_content
        else
          $stderr.puts "Test failed: #{result.error_message}" # rubocop:disable Style/StderrPuts
        end
      else
        Render.test_card(result, input_source)
        puts result.rss if options[:xml] && result.success
      end

      return if result.success

      raise Verdict, ErrorReporting.with_outline(result.error_message || 'Test failed', result.dom_outline)
    end

    feed_transport_options
    feed_emit_options
    desc 'apply [CONFIG_INPUT] [feed_name]', 'Print RSS built from YAML config to stdout (fails on 0 items)'
    long_desc <<~DESC, wrap: false
      Print RSS built from YAML config to stdout (fails on 0 items).
      CONFIG_INPUT is a YAML file or YAML text; without it, apply reads stdin (name stdin as -- -, after
      every option, to pass a feed_name).

      Examples:
        $ html2rss apply example.yml > feed.xml
        $ html2rss apply example.yml --format jsonfeed
        $ html2rss capture https://example.com/blog | html2rss apply
        $ html2rss apply --format jsonfeed -- - my_feed < feeds.yml
    DESC
    method_option :params, type: :hash, default: {}
    method_option :save, type: :boolean, default: false,
                         desc: 'Keep the config in a local feeds directory for your own instance, not ' \
                               'html2rss-configs (needs HTML2RSS_FEEDS_DIR)'
    method_option :id, type: :string, desc: "Feed id with --save (default: #{FeedsDirectory::FeedId::DEFAULT_RULE})"
    method_option :force, type: :boolean, default: false, desc: 'Replace an existing feed id with --save'
    # @param source [String, nil] YAML file path or '-'
    # @param feed_name [String, nil] optional named feed
    # @return [void]
    def apply(source = nil, feed_name = nil)
      config = load_apply_config(source, feed_name)
      config[:params] = options[:params] || {}
      apply_runtime_request_overrides!(config)
      apply_local_file_input!(config, options[:input]) if options[:input]

      ship(Html2rss.apply(config, **save_options))
    end

    desc 'feeds', 'List the feeds saved with apply --save in your local feeds directory, ' \
                  'not html2rss-configs (needs HTML2RSS_FEEDS_DIR)'
    long_desc <<~DESC, wrap: false
      List the feeds saved with apply --save in your local feeds directory, not html2rss-configs (needs HTML2RSS_FEEDS_DIR).

      Examples:
        $ html2rss feeds
        $ html2rss feeds --json
    DESC
    method_option :json, type: :boolean, default: false, desc: 'Output the list as JSON'
    # @return [void]
    def feeds
      entries = Html2rss.feeds
      if json_mode?
        puts(JSON.pretty_generate(feeds: entries.map(&:to_h),
                                  total: entries.size))
      else
        Render.feeds(entries)
      end
    end

    desc 'remove ID', 'Remove a feed saved with apply --save from your local feeds directory, ' \
                      'not html2rss-configs (needs HTML2RSS_FEEDS_DIR)'
    long_desc <<~DESC, wrap: false
      Remove a feed saved with apply --save from your local feeds directory, not html2rss-configs (needs HTML2RSS_FEEDS_DIR).
      ID is a feed id as `html2rss feeds` lists it. Asks first on a terminal; --yes (-y) skips the question
      and is required when stdin is not a terminal.

      Examples:
        $ html2rss remove example.com/blog
        $ html2rss remove example.com/blog --yes
    DESC
    method_option :yes, aliases: '-y', type: :boolean, default: false,
                        desc: 'Remove without asking (required when stdin is not a terminal)'
    # @param id [String] feed id as listed by `feeds`
    # @return [void]
    def remove(id)
      confirm_remove!(id) unless options[:yes]
      puts "Removed #{Html2rss.remove(id).id}"
    end

    feed_transport_options
    feed_emit_options
    desc 'scrape [URL]', 'Automatically source an RSS feed from a URL (one-shot auto-source)'
    long_desc <<~DESC, wrap: false
      Automatically source an RSS feed from a URL (one-shot auto-source).

      Examples:
        $ html2rss scrape https://example.com/blog
        $ html2rss scrape https://example.com/blog --format jsonfeed --limit 20
        $ html2rss scrape https://example.com/blog --input page.html
    DESC
    method_option :items_selector, type: :string, desc: 'CSS selector hint for items'
    method_option :limit, type: :numeric, desc: 'Max articles (auto-source)'
    method_option :max_pages, type: :numeric,
                              desc: 'rel=next pages to read, first included (default: 2; 1 turns it off)'
    method_option :keep_different_domain, type: :boolean, default: false,
                                          desc: 'Allow published items to link to any domain ' \
                                                'supplied by the source (no affiliation/safety check)'
    method_option :keep_sponsored, type: :boolean, default: false,
                                   desc: 'Keep items the page marks as sponsored (rel="sponsored" or ad labels)'
    method_option :resolution_scope, type: :string, enum: %w[section site],
                                     desc: 'How far entry resolution may leave the requested URL (default: section)'
    # @param url [String, nil]
    # @return [void]
    def scrape(url = nil)
      strategy, local_file_path, url = prepare_auto_inputs(url, options[:input])
      print_feed(scrape_feed_result_for(url, strategy, local_file_path))
    end

    desc 'validate [CONFIG_FILES...]', 'Validate one or more YAML configs against the JSON Schema'
    long_desc <<~DESC, wrap: false
      Validate one or more YAML configs against the JSON Schema.
      With no CONFIG_FILES, or -- - after every option, reads one config from stdin. Globs are expanded.

      Examples:
        $ html2rss validate example.yml
        $ html2rss validate 'configs/**/*.yml' -q
        $ html2rss capture https://example.com/blog | html2rss validate
    DESC
    method_option :params, type: :hash, default: {}
    method_option :quiet, aliases: '-q', type: :boolean, default: false, desc: 'Print failures only'
    # @param files [Array<String>] file paths or globs
    # @return [void]
    def validate(*files)
      Validate.run(files, params: options[:params] || {}, out: options[:quiet] ? StringIO.new : $stdout)
    end

    desc 'schema', 'Print or export the configuration JSON Schema'
    long_desc <<~DESC, wrap: false
      Print or export the configuration JSON Schema.

      Examples:
        $ html2rss schema
        $ html2rss schema --write html2rss-config.schema.json
    DESC
    method_option :pretty, type: :boolean, default: true, desc: 'Pretty-print JSON'
    method_option :write, aliases: '-w', type: :string, desc: 'Write schema to file path'
    # @return [void]
    def schema
      schema_json = Html2rss.schema_json(pretty: options.fetch(:pretty, true))
      if options[:write]
        FileUtils.mkdir_p(File.dirname(options[:write]))
        File.write(options[:write], "#{schema_json}\n")
        puts options[:write]
      else
        puts schema_json
      end
    end

    desc 'mcp', 'Start the MCP server for AI agent and IDE consumption'
    long_desc <<~DESC, wrap: false
      Start the MCP server for AI agent and IDE consumption (stdio by default; http binds 127.0.0.1).

      Examples:
        $ html2rss mcp
        $ html2rss mcp --transport http --port 8080
    DESC
    method_option :transport, type: :string, enum: %w[stdio http], default: 'stdio'
    method_option :port, type: :numeric, default: 8080
    # @return [void]
    def mcp
      Html2rss::MCP.start(transport: options[:transport].to_sym, port: options[:port])
    rescue Html2rss::MCP::Server::HttpTransportUnavailable => error
      raise Thor::Error, error.message
    end

    desc 'doctor [TYPE]', 'Runtime preflight checks (botasaurus)'
    long_desc <<~DESC, wrap: false
      Runtime preflight checks (botasaurus). Prints the check result as JSON to stderr.

      Examples:
        $ html2rss doctor
        $ html2rss doctor botasaurus --sample https://example.com/
    DESC
    method_option :sample, type: :string, desc: 'Optional URL for a Botasaurus sample scrape'
    # @param type [String, nil] check type (default: botasaurus)
    # @return [void]
    def doctor(type = 'botasaurus')
      case type.to_s
      when 'botasaurus'
        result = Html2rss::CLI::Doctor::Botasaurus.call(sample_url: options[:sample])
        explain_json!(result.to_h)
        raise Thor::Error, result.message unless result.ok
      else
        raise UsageError, "Unknown doctor type: #{type}. Supported: botasaurus"
      end
    end

    desc 'version', 'Print the html2rss version'
    long_desc <<~DESC, wrap: false
      Print the html2rss version (also --version and -v).

      Examples:
        $ html2rss version
        $ html2rss -v
    DESC
    # @return [void]
    def version
      puts Html2rss::VERSION
    end

    no_commands do
      # Runs the command at the log level --quiet or --verbose asks for, then restores the previous one.
      # A command with its own +quiet+ option (test, validate) keeps that meaning only.
      # @param command [Thor::Command]
      # @return [Object] the command result
      def invoke_command(command, *)
        level = cli_log_level(command)
        return super unless level

        previous = Html2rss.defaults.log_level
        Html2rss.configure { |config| config.log_level = level }
        begin
          super
        ensure
          Html2rss.configure { |config| config.log_level = previous }
        end
      end
    end

    private

    def cli_log_level(command)
      if options[:verbose] then :debug
      elsif options[:quiet] && !command.options.key?(:quiet) then :error
      end
    end

    def with_recon_targets(target)
      raise UsageError, 'A target URL, --file, or stdin (-- -) is required' unless target || options[:file]

      targets = resolve_recon_targets(target, options[:file])
      if targets.urls.empty?
        raise Thor::Error,
              'The candidate list has no URLs (blank lines and # comments are skipped)'
      end

      yield targets
    end

    def resolve_recon_targets(target, file_opt)
      if file_opt
        ReconTargets.new(parse_recon_lines(read_candidate_file(file_opt)), true)
      elsif target == '-'
        ReconTargets.new(parse_recon_lines($stdin.readlines.map(&:chomp)), true)
      else
        ReconTargets.new(Array(target), false)
      end
    end

    def read_candidate_file(path)
      File.readlines(path)
    rescue SystemCallError => error
      raise Thor::Error, "Cannot read #{path}: #{SystemCallError.new(nil, error.errno).message}"
    end

    def parse_recon_lines(lines)
      lines.filter_map do |line|
        stripped = line.strip
        next if stripped.empty? || stripped.start_with?('#')

        stripped.include?("\t") ? stripped.split("\t", 2).last.strip : stripped
      end
    end

    def recon_verdict_filter
      options[:verdict] && Curation::Recon::Verdict[options[:verdict].downcase]
    rescue InvalidOption => error
      raise UsageError, error.message
    end

    def assert_recon_verdict_match!(filtered, results)
      return if !options[:verdict] || !filtered.empty? || results.empty?

      raise Thor::Error, "No results matched verdict #{options[:verdict].upcase}"
    end

    def render_recon(results, targets)
      return Render.recon_urls(results) if options[:url_only]
      return Render.json(targets.payload(results.map(&:to_h))) if json_mode?

      options[:format] == 'tsv' ? Render.recon_tsv(results) : Render.recon_cards(results)
    end

    def json_mode? = ErrorReporting.json_mode?(options)

    def confirm_remove!(id)
      return if $stdin.tty? && yes?("Remove #{id}? [y/N]")

      raise UsageError, "Not removed: #{id} needs confirmation. Run 'html2rss remove #{id} --yes' to remove it."
    end

    def print_feed(feed_res)
      explain_json!(feed_res.status.to_h) if options[:explain]
      yield feed_res if block_given?
      jsonfeed = options[:format] == 'jsonfeed'
      puts(jsonfeed ? JSON.pretty_generate(feed_res.to_json_feed) : feed_res.to_rss)
    end

    def handle_capture_output(result, url) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
      if options[:output_dir]
        dir = File.join(options[:output_dir], Html2rss::Url.from_absolute(url).host.to_s.delete_prefix('www.'))
        FileUtils.mkdir_p(dir)
        file_path = File.join(dir, 'index.yml')
        File.write(file_path, result.yaml)
        puts "Wrote captured config to #{file_path}"
      elsif options[:write]
        FileUtils.mkdir_p(File.dirname(options[:write]))
        File.write(options[:write], result.yaml)
        puts "Wrote captured config to #{options[:write]}"
      else
        puts result.yaml
      end
    end

    def read_config_input(input)
      if input.nil? || input == '-'
        [$stdin.read, 'stdin']
      elsif File.file?(input)
        [File.read(input), input]
      else
        [input, 'raw_string']
      end
    end

    def apply_runtime_request_overrides!(config)
      clear_blank_request_overrides!(config)
      request_controls.apply_to(config)
    end

    def clear_blank_request_overrides!(config)
      config.delete(:strategy) if config[:strategy].nil?

      request_config = config[:request]
      return unless request_config.is_a?(Hash)

      %i[max_redirects max_requests].each do |key|
        request_config.delete(key) if request_config[key].nil?
      end
      config.delete(:request) if request_config.empty?
    end

    def apply_local_file_input!(config, input_path)
      file_path = check_file_exists!(input_path)
      config[:strategy] = :local_file
      config[:request] = (config[:request] || {}).merge(local_file_path: file_path)

      return unless config.dig(:channel, :url).to_s.empty?

      config[:channel] = (config[:channel] || {}).merge(
        url: detect_base_url!(file_path, 'Please specify a channel.url in the config.')
      )
    end

    def prepare_auto_inputs(url, input_option)
      if input_option.nil?
        raise UsageError, 'A URL is required unless --input is specified' unless url

        return [current_strategy, nil, url]
      end

      file_path = check_file_exists!(input_option)
      detected_url = url || detect_base_url!(
        file_path, 'Please specify a URL: html2rss <command> [URL] --input <file>'
      )

      [:local_file, file_path, detected_url]
    end

    def ship(result)
      print_feed(result) { |feed_res| raise Thor::Error, EMPTY_FEED_MESSAGE if feed_res.empty? }
      say_error "Saved #{result.saved.id}" if options[:save]
    end

    def save_options = options.to_h.transform_keys(&:to_sym).slice(:save, :id, :force)

    def request_controls
      Html2rss::Config::RequestControls.from_cli_options(
        strategy: options[:strategy],
        max_redirects: options[:max_redirects],
        max_requests: options[:max_requests]
      )
    end

    def current_strategy
      options[:strategy]&.to_sym || :auto
    end

    def load_apply_config(source, feed_name)
      return Html2rss.config_from_yaml_file(source.to_s, feed_name) if File.file?(source.to_s)

      raw_content, = read_config_input(source)
      Config.from_yaml(raw_content)
    end

    def scrape_feed_result_for(url, strategy, local_file_path)
      Html2rss.scrape(
        url,
        strategy:,
        items_selector: options[:items_selector],
        max_redirects: options[:max_redirects],
        max_requests: options[:max_requests],
        local_file_path:,
        limit: options[:limit],
        **scrape_overrides
      )
    end

    def capture_options
      options.slice(*%w[items_selector title summary force enhance limit max_pages id directory
                        max_redirects max_requests])
             .transform_keys(&:to_sym)
    end

    def scrape_overrides
      { keep_different_domain: options[:keep_different_domain], keep_sponsored: options[:keep_sponsored],
        resolution_scope: options[:resolution_scope], max_pages: options[:max_pages] }
    end

    def explain_json!(payload)
      $stderr.puts JSON.pretty_generate(payload) # rubocop:disable Style/StderrPuts
    end

    def capture_explain_payload(result)
      payload = result.to_h.slice(:articles_count, :channel_title, :has_selectors, :segment_strategy,
                                  :selected_strategy, :inferred_topics, :admission_drops).compact
      result.pages_read.positive? ? payload.merge(pages_read: result.pages_read) : payload
    end

    def check_file_exists!(path)
      File.expand_path(path).tap do |file_path|
        raise Thor::Error, "Input file does not exist: #{path}" unless File.exist?(file_path)
      end
    end

    def detect_base_url!(file_path, error_hint)
      Html2rss::Url.extract_from_html(File.read(file_path))&.to_s ||
        raise(Thor::Error, "Could not auto-detect a base URL from HTML metadata. #{error_hint}")
    end
  end
end
