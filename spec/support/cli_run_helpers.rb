# frozen_string_literal: true

require 'shellwords'

# Runs Html2rss::CLI command lines in examples that Thor would otherwise end with exit.
module CliRunHelpers
  # Fails the example on an unexpected Thor exit, which would otherwise end the rspec run.
  #
  # @param argv [Array<String>] command line
  # @return [void]
  def run_cli(argv)
    Html2rss::CLI.start(argv)
  rescue SystemExit => error
    raise "html2rss #{argv.join(' ')} exited with status #{error.status}"
  end

  # Runs the command line and tolerates any exit, for examples that look only at the output.
  #
  # @param argv [Array<String>] command line
  # @return [void]
  def run_any(argv)
    Html2rss::CLI.start(argv)
  rescue SystemExit
    nil
  end

  # Captures a command's --help output.
  #
  # @param name [String] command name
  # @return [String] the help text
  def help_text(name)
    stdout = $stdout
    $stdout = StringIO.new
    run_cli([name, '--help'])
    $stdout.string
  ensure
    $stdout = stdout
  end

  # The html2rss command lines in one help example: a pipeline splits into its commands.
  def example_commands(help)
    help.scan(/^ +\$ (.+)$/).flatten.flat_map { _1.split(' | ') }
  end

  # Parses one example command line as Thor would, without running it; drops shell redirections.
  # @return [Array<String>] positional arguments too many for the command (empty when it parses)
  def parse_example(line)
    program, name, *args = Shellwords.split(line).slice_before { %w[< >].include?(_1) }.first
    raise "#{line} does not start with html2rss" unless program == 'html2rss'

    command = example_command(name)
    parser = Thor::Options.new(Html2rss::CLI.class_options.merge(command.options))
    parser.parse(args)
    parser.check_unknown!
    excess_arguments(command, parser.remaining)
  end

  # The command an example names, through the CLI's aliases (+-v+, +feed+).
  def example_command(name) = Html2rss::CLI.all_commands.fetch(Html2rss::CLI.map.fetch(name, name).to_s)

  # Positional arguments beyond what the command's method accepts.
  def excess_arguments(command, positional)
    parameters = Html2rss::CLI.instance_method(command.name).parameters
    return [] if parameters.any? { _1.first == :rest }

    positional.drop(parameters.count { %i[req opt].include?(_1.first) })
  end

  # A failed schema test result, for commands that render one.
  #
  # @return [Html2rss::Curation::Test::Result]
  def failed_test_result
    Html2rss::Curation::Test::Result.new(
      success: false, item_count: 0, sample_items: [], channel_title: nil, channel_url: nil, strategy_used: nil,
      duration_seconds: 0.0, validation_issues: [], error_message: 'Configuration schema validation failed',
      failure_kind: Html2rss::Curation::Test::FailureKind[:schema], rss: nil
    )
  end

  # A recon DEFER result for one listing URL.
  #
  # @return [Html2rss::Curation::Recon::Result]
  def recon_defer
    Html2rss::Curation::Recon::Result.new(
      requested_url: 'https://a.test/', final_url: 'https://a.test/', status: 200,
      verdict: Html2rss::Curation::Recon::Verdict[:defer], native_feed: nil, surface_category: 'listing',
      articles_count: 1, scheme_downgrade: false, notes: [], html_bytesize: 1
    )
  end
end
