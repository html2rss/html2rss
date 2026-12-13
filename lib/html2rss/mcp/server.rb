# frozen_string_literal: true

module Html2rss
  module MCP
    ##
    # Thin MCP wire adapter over public html2rss APIs.
    #
    # Ownership: scraping/capture/validate/feed stay on gem entrypoints
    # ({Html2rss.scrape}, {Curation::Capture.build}, {Config.validate}, {Html2rss.feed_result}).
    # This module maps MCP kwargs to those APIs, then {Outcome} + {Contract} shape the envelope.
    #
    # Strategy note: MCP +auto+ passes through to FeedPipeline AutoStrategy
    # (default → botasaurus). Concrete strategies are used as-is.
    # Botasaurus requires +BOTASAURUS_SCRAPER_URL+.
    module Server # rubocop:disable Metrics/ModuleLength
      # MCP server display name.
      SERVER_NAME = 'html2rss'
      # MCP server version (mirrors the gem version).
      SERVER_VERSION = Html2rss::VERSION
      # Loopback bind for HTTP transport (local use only).
      HTTP_BIND_HOST = '127.0.0.1'

      # Supported transport names.
      TRANSPORTS = Set[:stdio, :http].freeze

      # Raised when the HTTP transport's optional gems (+rackup+, +webrick+) cannot be loaded.
      class HttpTransportUnavailable < Html2rss::Error
        # @return [Symbol]
        def kind = :environment
      end

      # Declarative MCP resource registrations consumed by {register_resources}.
      RESOURCES = [
        {
          uri: 'html2rss://schema',
          name: 'Configuration JSON Schema',
          description: 'Full JSON Schema for html2rss feed configurations',
          mime_type: 'application/json',
          body: lambda {
            [{ uri: 'html2rss://schema', mimeType: 'application/json',
               text: Html2rss::Config::Schema.json_schema_json(pretty: true) }]
          }
        },
        {
          uri: 'html2rss://extractors',
          name: 'Available Extractors',
          description: 'Registered extractor names for selector configs ' \
                       '(full option docs live in html2rss://schema $defs)',
          mime_type: 'application/json',
          body: lambda {
            extractors = Html2rss::Selectors::Extractors::NAME_TO_CLASS.keys.map(&:to_s).sort
            [{ uri: 'html2rss://extractors', mimeType: 'application/json',
               text: JSON.pretty_generate(extractors) }]
          }
        },
        {
          uri: 'html2rss://strategies',
          name: 'Available Strategies',
          description: 'Published MCP request strategy names',
          mime_type: 'application/json',
          body: lambda {
            [{ uri: 'html2rss://strategies', mimeType: 'application/json',
               text: JSON.generate(Contract::STRATEGIES) }]
          }
        },
        {
          uri: 'html2rss://runtime',
          name: 'Runtime capabilities',
          description: 'Gem version, MCP contract version, catalog fingerprint, tool names, and Botasaurus config',
          mime_type: 'application/json',
          body: lambda {
            [{ uri: 'html2rss://runtime', mimeType: 'application/json',
               text: JSON.pretty_generate(Runtime.snapshot.to_h) }]
          }
        }
      ].freeze

      # Declarative MCP prompt registrations; SDK argument objects built at {register_prompts} time.
      PROMPTS = [
        {
          name: 'scrape-webpage',
          description: 'Guided one-shot scrape: one scrape call (auto already falls back)',
          arguments: [{ name: 'url', description: 'URL to scrape', required: true }],
          body: ->(args) { Outcome::Playbook.scrape_webpage_prompt(args.fetch(:url)) }
        },
        {
          name: 'capture-feed-config',
          description: 'Guided capture → test → apply; YAML draft plus catalog rewrite',
          arguments: [{ name: 'url', description: 'URL to analyze', required: true }],
          body: ->(args) { Outcome::Playbook.capture_feed_config_prompt(args.fetch(:url)) }
        }
      ].freeze

      class << self # rubocop:disable Metrics/ClassLength
        ##
        # Starts the MCP server with the given transport.
        #
        # Points {Html2rss.logger} at +$stderr+ so stdio JSON-RPC on stdout stays
        # intact, and raises the process log level to +info+ unless +LOG_LEVEL+ is set.
        # A foreground watcher then sees the start banner, tool calls, and pipeline warns.
        #
        # @param transport [Symbol] +:stdio+ or +:http+
        # @param port [Integer] port for HTTP transport
        # @raise [InvalidOption] for an unknown transport
        # @raise [HttpTransportUnavailable] when +:http+ is requested without the rackup and webrick gems
        def start(transport: :stdio, port: 8080)
          raise InvalidOption, "Unknown transport: #{transport.inspect}" unless TRANSPORTS.include?(transport)

          configure_daemon_logging!
          Runtime.install_response_cache!
          app = build
          Log.info(start_banner(transport:, port:))
          return start_http(app, port:) if transport == :http

          ::MCP::Server::Transports::StdioTransport.new(app).open
        end

        ##
        # Builds the configured MCP protocol server (tools/resources/prompts).
        #
        # @return [::MCP::Server]
        def build # rubocop:disable Metrics/MethodLength -- protocol server construction
          require_relative 'server/protocol_server'
          ProtocolServer.new(
            name: SERVER_NAME,
            title: SERVER_NAME,
            version: SERVER_VERSION,
            instructions: instructions_text,
            configuration: protocol_configuration
          ).tap do |server|
            register_tools(server)
            register_resources(server)
            register_prompts(server)
          end
        end

        private

        def configure_daemon_logging!
          Html2rss.configure do |config|
            config.logger = Logger.new($stderr)
            config.log_level = ENV.fetch('LOG_LEVEL', :info)
          end
        end

        def start_banner(transport:, port:)
          bind = transport == :http ? " bind=#{HTTP_BIND_HOST}:#{port}" : ''
          "html2rss MCP #{SERVER_VERSION} starting transport=#{transport}#{bind}"
        end

        def protocol_configuration
          ::MCP::Configuration.new.tap do |config|
            config.exception_reporter = lambda { |error, server_context|
              report_protocol_exception(error, server_context)
            }
            config.around_request = lambda { |data, &block|
              around_protocol_request(data, &block)
            }
            config.validate_tool_call_results = true
          end
        end

        def report_protocol_exception(error, server_context)
          detail = server_context.is_a?(Hash) && server_context[:error]
          suffix = detail ? " (#{detail})" : ''
          Log.error("#{error.class}: #{error.message}#{suffix}")
        end

        def around_protocol_request(data)
          return yield unless log_protocol_request?(data)

          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          begin
            Log.info(protocol_request_line('start', data))
            yield
          ensure
            duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
            Log.info(protocol_request_line('done', data, duration:))
          end
        end

        def log_protocol_request?(data)
          method = data[:method]
          method.is_a?(String) &&
            method != ::MCP::Methods::PING &&
            !::MCP::Methods.notification?(method)
        end

        def protocol_request_line(phase, data, duration: nil)
          parts = ['mcp', phase, data[:method], *protocol_request_labels(data)]
          parts << format('%.2fs', duration) if duration
          parts << "error=#{data[:error]}" if data[:error]
          parts.join(' ')
        end

        def protocol_request_labels(data)
          [
            data[:tool_name] && "tool=#{data[:tool_name]}",
            data[:prompt_name] && "prompt=#{data[:prompt_name]}",
            data[:resource_uri] && "uri=#{data[:resource_uri]}"
          ].compact
        end

        def start_http(app, port:) # rubocop:disable Metrics/MethodLength -- require + bind + LoadError message
          require 'rackup'
          require 'rackup/handler/webrick'
          require 'webrick'

          handler = ::MCP::Server::Transports::StreamableHTTPTransport.new(app, stateless: true)
          Rackup::Handler::WEBrick.run(
            handler,
            Host: HTTP_BIND_HOST,
            Port: port,
            Logger: Html2rss.logger
          )
        rescue LoadError => error
          raise HttpTransportUnavailable,
                'HTTP transport requires the rackup and webrick gems ' \
                "(#{error.message}). Install them or use --transport stdio."
        end

        def instructions_text
          Outcome::Playbook.instructions
        end

        def tool_error_response(error, url, tool)
          Log.error("mcp error #{error.class}: #{error.message}")
          Contract.response(Outcome.from_error(error, url:, tool:))
        end

        def handle_tool_call(tool, url, &)
          outcome, cache_ages = RequestService.observe_cache_hits(&)
          Contract.response(outcome, cache_ages:)
        rescue Html2rss::ContractError
          raise
        rescue StandardError => error
          tool_error_response(error, url, tool)
        end

        def register_tools(server)
          Tools::TOOLS.each { |tool| register_envelope_tool(server, tool) }
        end

        # rubocop:disable-next Metrics/MethodLength -- listing fields stay together
        def register_envelope_tool(server, tool)
          invoke = ->(url, &block) { handle_tool_call(tool.name, url, &block) }
          server.define_tool(
            name: tool.name,
            title: tool.title,
            description: tool.description,
            annotations: tool.annotations,
            input_schema: tool.input_schema,
            output_schema: Contract.output_schema
          ) do |**kwargs|
            args = kwargs.dup
            args.delete(:server_context)
            invoke.call(args[:url]) { tool.call.call(**args) }
          end
        end

        def register_resources(server)
          RESOURCES.each do |entry|
            server.define_resource(
              uri: entry[:uri],
              name: entry[:name],
              description: entry[:description],
              mime_type: entry[:mime_type]
            ) do |server_context: nil| # rubocop:disable Lint/UnusedBlockArgument
              entry[:body].call
            end
          end
        end

        def register_prompts(server) # rubocop:disable Metrics/MethodLength -- prompt argument mapping
          to_result = ->(text) { prompt_result(text) }
          PROMPTS.each do |entry|
            arguments = entry[:arguments].map do |spec|
              ::MCP::Prompt::Argument.new(name: spec[:name], description: spec[:description],
                                          required: spec.fetch(:required, false))
            end
            server.define_prompt(
              name: entry[:name],
              description: entry[:description],
              arguments:
            ) do |args, server_context:| # rubocop:disable Lint/UnusedBlockArgument
              to_result.call(entry[:body].call(args))
            end
          end
        end

        def prompt_result(text)
          ::MCP::Prompt::Result.new(
            messages: [
              ::MCP::Prompt::Message.new(role: 'user', content: ::MCP::Content::Text.new(text))
            ]
          )
        end
      end
    end
  end
end
