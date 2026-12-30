# frozen_string_literal: true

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
end
