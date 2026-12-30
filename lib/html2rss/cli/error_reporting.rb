# frozen_string_literal: true

module Html2rss
  class CLI < Thor
    ##
    # Single owner of CLI error reporting: every command runs through
    # +invoke_command+, so a gem error prints one message instead of a stack trace, and
    # {Start#start} prints every error and picks the exit status: 2 for a {UsageError}, else 1.
    # In JSON mode an error prints as one {envelope} object, except a {Verdict}, whose result is already on stdout.
    # A ContractError is a bug (not an Html2rss::Error) and keeps its trace.
    module ErrorReporting
      # Most outline lines printed after an error message.
      OUTLINE_LINES = 10

      # Exit status of a {UsageError}; every other failure exits 1.
      USAGE_STATUS = 2

      ##
      # A failure with a stable code: an {ErrorKind} name for a gem error, else +other+.
      class Failure < Thor::Error
        # @return [Symbol]
        attr_reader :code

        # @param message [String]
        # @param code [Symbol]
        def initialize(message, code:)
          super(message)
          @code = code
        end
      end

      ##
      # The command line was written wrong (unknown command or switch, bad or missing argument).
      class UsageError < Failure
        # @param message [String]
        def initialize(message) = super(message, code: :usage)
      end

      ##
      # A command printed its result and that result failed (+test+): the message stays plain text.
      class Verdict < Thor::Error; end

      # Thor errors caused by how the command line was written, not by the command's work.
      USAGE_ERRORS = [Thor::UndefinedCommandError, Thor::AmbiguousCommandError, Thor::UnknownArgumentError,
                      Thor::RequiredArgumentMissingError, Thor::MalformattedArgumentError,
                      Thor::InvocationError].freeze

      # The one JSON-mode decision: commands pass their options, {Start#start} the {argv_options}.
      # @param opts [Hash] parsed options
      # @option opts [Boolean] :json +--json+
      # @option opts [String, nil] :format +--format+ value
      # @return [Boolean] whether the command writes JSON (+--json+ or +--format json+)
      def self.json_mode?(opts) = opts[:json] || opts[:format] == 'json'

      # The switches {argv_options} reads, parsed by Thor's own parser.
      ARGV_SWITCHES = { json: Thor::Option.new(:json, type: :boolean),
                        format: Thor::Option.new(:format, type: :string) }.freeze

      # The +--json+ and +--format+ options as Thor parses them, for a line that may not have parsed in full:
      # other switches are skipped, +--no-json+ and +--json=false+ are off, and parsing stops at +--+.
      # @param argv [Array<String>] the command line
      # @return [Hash] the +json+ and +format+ options the line gives
      def self.argv_options(argv) = Thor::Options.new(ARGV_SWITCHES, {}, false, true).parse(argv)

      # @param error [StandardError]
      # @return [String] one JSON object: +{"error":{"code":...,"message":...}}+; the code is the {Failure} code,
      #   +other+ for any other Thor::Error and +internal+ for an error that is not a Thor::Error
      def self.envelope(error)
        code = case error
               when Failure then error.code
               when Thor::Error then :other
               else :internal
               end
        JSON.generate(error: { code:, message: error.message })
      end

      # @param error [StandardError]
      # @param json [Boolean] whether the command line asked for JSON
      # @return [String] the {envelope} in JSON mode, else the message
      def self.report(error, json:)
        json && !error.instance_of?(Verdict) ? envelope(error) : error.message
      end

      # @param error [Thor::Error] a {USAGE_ERRORS} error
      # @param command [String, nil] the command the line named, when it exists
      # @return [String] the error message, followed by where to read the usage
      def self.with_usage_hint(error, command)
        hint = if command
                 "Run 'html2rss help #{command}' for usage."
               else
                 "Run 'html2rss help' for the list of commands."
               end
        "#{error}\n#{hint}"
      end

      # @param message [String]
      # @param outline [Array<Hash>] {Curation::DomOutline} entries
      # @return [String] the message, followed by up to {OUTLINE_LINES} repeated containers when there are any
      def self.with_outline(message, outline)
        return message if outline.empty?

        lines = outline.first(OUTLINE_LINES).map { |entry| "  #{entry[:selector]} x#{entry[:count]} #{entry[:sample]}" }
        [message, 'Repeated containers on the page:', *lines].join("\n")
      end

      ##
      # Thor's +start+, with the exit status chosen by {ErrorReporting}. In JSON mode any error becomes the
      # {envelope}; in plain mode an error that is not a Thor::Error is a bug and keeps its backtrace, as a
      # ContractError does in every mode.
      module Start
        # @param given_args [Array<String>]
        # @param config [Hash]
        # @return [void]
        def start(given_args = ARGV, config = {})
          dispatch(nil, given_args.dup, nil, config)
        rescue Errno::EPIPE
          exit # a closed pipe (| head) ends the command quietly
        rescue Html2rss::ContractError
          raise # a broken contract is a bug: keep its trace in every mode
        rescue StandardError => error
          json = ErrorReporting.json_mode?(ErrorReporting.argv_options(given_args))
          raise if config[:debug] || ENV['THOR_DEBUG'] == '1' || !(json || error.is_a?(Thor::Error))

          $stderr.puts ErrorReporting.report(error, json:) # rubocop:disable Style/StderrPuts
          exit(error.instance_of?(UsageError) ? USAGE_STATUS : 1)
        end
      end

      # @return [Object] the command result
      # @raise [Failure] for any non-contract Html2rss::Error, coded by its kind
      def invoke_command(...)
        super
      rescue Html2rss::Error => error
        raise Failure.new(gem_error_message(error), code: error.kind)
      end

      private

      # @param error [Html2rss::Error]
      # @return [String] message, with a retry hint for request limits and the page outline of an empty extraction
      def gem_error_message(error)
        ErrorReporting.with_outline(error_text(error), error.diagnostics.fetch(:dom_outline, []))
      end

      def error_text(error)
        case error
        when RequestService::RedirectLimitReached
          "#{error}. HTTP redirects and meta refreshes share one budget; " \
          'retry with higher --max-redirects or use the final URL directly.'
        when RequestService::RequestBudgetExceeded
          "#{error}. retry with higher --max-requests or increase request.max_requests in config."
        else error.message
        end
      end
    end
  end
end
