# frozen_string_literal: true

module Html2rss
  class CLI < Thor
    ##
    # Single owner of CLI error reporting: every command runs through
    # +invoke_command+, so a gem error prints one message instead of a stack trace, and
    # {Start#start} prints every error and picks the exit status: 2 for a {UsageError}, else 1.
    # A ContractError is a bug (not an Html2rss::Error) and keeps its trace.
    module ErrorReporting
      # Most outline lines printed after an error message.
      OUTLINE_LINES = 10

      # Exit status of a {UsageError}; every other failure exits 1.
      USAGE_STATUS = 2

      ##
      # The command line was written wrong (unknown command or switch, bad or missing argument).
      class UsageError < Thor::Error; end

      # Thor errors caused by how the command line was written, not by the command's work.
      USAGE_ERRORS = [Thor::UndefinedCommandError, Thor::AmbiguousCommandError, Thor::UnknownArgumentError,
                      Thor::RequiredArgumentMissingError, Thor::MalformattedArgumentError,
                      Thor::InvocationError].freeze

      # The one JSON-mode decision: commands pass their options, {Start#start} the options it reads off argv.
      # @param opts [Hash] options with +:json+ and +:format+
      # @return [Boolean] whether the command writes JSON (+--json+ or +--format json+)
      def self.json_mode?(opts) = opts[:json] || opts[:format] == 'json'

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
      # Thor's +start+, with the exit status chosen by {ErrorReporting}.
      module Start
        # @param given_args [Array<String>]
        # @param config [Hash]
        # @return [void]
        def start(given_args = ARGV, config = {})
          config[:shell] ||= Thor::Base.shell.new
          dispatch(nil, given_args.dup, nil, config)
        rescue Thor::Error => error
          raise if config[:debug] || ENV['THOR_DEBUG'] == '1'

          config[:shell].error(error.message)
          exit(error.is_a?(UsageError) ? USAGE_STATUS : 1) if exit_on_failure?
        rescue Errno::EPIPE
          exit # a closed pipe (| head) ends the command quietly
        end
      end

      # @return [Object] the command result
      # @raise [Thor::Error] for any non-contract Html2rss::Error
      def invoke_command(...)
        super
      rescue Html2rss::Error => error
        raise Thor::Error, gem_error_message(error)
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
