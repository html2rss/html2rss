# frozen_string_literal: true

require 'shellwords'
require_relative '../../support/cli_run_helpers'

RSpec.describe Html2rss::CLI do
  include CliRunHelpers

  def failed_test_result
    Html2rss::Curation::Test::Result.new(
      success: false, item_count: 0, sample_items: [], channel_title: nil, channel_url: nil, strategy_used: nil,
      duration_seconds: 0.0, validation_issues: [], error_message: 'Configuration schema validation failed',
      failure_kind: Html2rss::Curation::Test::FailureKind[:schema], rss: nil
    )
  end

  def recon_defer
    Html2rss::Curation::Recon::Result.new(
      requested_url: 'https://a.test/', final_url: 'https://a.test/', status: 200,
      verdict: Html2rss::Curation::Recon::Verdict[:defer], native_feed: nil, surface_category: 'listing',
      articles_count: 1, scheme_downgrade: false, notes: [], html_bytesize: 1
    )
  end

  describe 'version' do
    [%w[version], %w[--version], %w[-v]].each do |argv|
      it "prints the gem version for `#{argv.join(' ')}`" do
        expect { run_cli(argv) }.to output("#{Html2rss::VERSION}\n").to_stdout
      end
    end
  end

  describe 'usage errors', mutant_expression: %w[Html2rss::CLI Html2rss::CLI::ErrorReporting.with_usage_hint
                                                 Html2rss::CLI::ErrorReporting::Start#start] do
    {
      %w[nosuchcmd] => "Run 'html2rss help' for the list of commands.",
      %w[s] => "Run 'html2rss help' for the list of commands.",
      %w[s --help] => "Run 'html2rss help' for the list of commands.",
      %w[-q] => "Run 'html2rss help' for the list of commands.",
      %w[--verbose --no-quiet] => "Run 'html2rss help' for the list of commands.",
      %w[--quiet --bogus] => "Run 'html2rss help' for the list of commands.",
      %w[-q --bogus feeds] => "Run 'html2rss help' for the list of commands.",
      %w[nosuchcmd --help] => "Run 'html2rss help' for the list of commands.",
      %w[inspect --bogus] => "Run 'html2rss help inspect' for usage.",
      %w[test --min-items abc] => "Run 'html2rss help test' for usage.",
      %w[remove] => "Run 'html2rss help remove' for usage.",
      %w[feed --bogus] => "Run 'html2rss help apply' for usage."
    }.each do |argv, hint|
      it "ends `#{argv.join(' ')}` with a help hint and exits 2", :aggregate_failures do
        expect { described_class.start(argv) }
          .to raise_error(SystemExit) { |error| expect(error.status).to eq(2) }
          .and output(/#{Regexp.escape(hint)}\n\z/).to_stderr
      end
    end

    it 'keeps a leading switch of a command on the unknown-switch path', :aggregate_failures do
      allow(File).to receive(:write)
      expect { described_class.start(%w[--write schema capture]) }
        .to raise_error(SystemExit) { |error| expect(error.status).to eq(2) }
        .and output(/\AUnknown switches "--write"\n/).to_stderr
      expect(File).not_to have_received(:write)
    end

    it 'does not take the value of a leading switch for the command', :aggregate_failures do
      expect { described_class.start(%w[--strategy feeds scrape https://example.com/]) }
        .to raise_error(SystemExit) { |error| expect(error.status).to eq(2) }
        .and output(/\AUnknown switches "--strategy"\n/).to_stderr
    end

    it 'names the leading switch that has no command' do
      expect { described_class.start(%w[-q]) }
        .to raise_error(SystemExit)
        .and output(/\AUnknown switches "-q"\n/).to_stderr
    end

    it 'keeps the error message before the hint' do
      expect { described_class.start(%w[nosuchcmd]) }
        .to raise_error(SystemExit)
        .and output(/\ACould not find command "nosuchcmd"\.\n/).to_stderr
    end

    it 'keeps runtime failures free of the usage hint and exits 1', :aggregate_failures do
      allow(Html2rss::Curation::Recon).to receive(:batch).and_return([recon_defer])
      expect { described_class.start(%w[recon https://a.test/ --verdict BUILD]) }
        .to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
        .and output("No results matched verdict BUILD\n").to_stderr
    end

    it 'exits 2 for an unknown doctor type', :aggregate_failures do
      expect { described_class.start(%w[doctor nosuchtype]) }
        .to raise_error(SystemExit) { |error| expect(error.status).to eq(2) }
        .and output("Unknown doctor type: nosuchtype. Supported: botasaurus\n").to_stderr
    end

    it 'exits 2 for an unknown --verdict before probing anything', :aggregate_failures do
      allow(Html2rss::Curation::Recon).to receive(:batch)
      expect { described_class.start(%w[recon https://a.test/ --verdict XX]) }
        .to raise_error(SystemExit) { |error| expect(error.status).to eq(2) }
        .and output("unknown verdict: \"xx\"\n").to_stderr
      expect(Html2rss::Curation::Recon).not_to have_received(:batch)
    end

    [%w[inspect], %w[recon], %w[scrape], %w[capture]].each do |argv|
      it "exits 2 when `#{argv.join(' ')}` has no target", :aggregate_failures do
        expect { described_class.start(argv) }
          .to raise_error(SystemExit) { |error| expect(error.status).to eq(2) }
          .and output(/required/).to_stderr
      end
    end

    it 'reads ARGV when no arguments are given' do
      stub_const('ARGV', %w[version])
      expect { described_class.start }.to output("#{Html2rss::VERSION}\n").to_stdout
    end

    it 'leaves the caller argv untouched', :aggregate_failures do
      argv = %w[version]
      expect { run_cli(argv) }.to output.to_stdout
      expect(argv).to eq(%w[version])
    end

    it 'raises the error under THOR_DEBUG=1 instead of exiting' do
      stub_const('ENV', ENV.to_h.merge('THOR_DEBUG' => '1'))
      expect { described_class.start(%w[nosuchcmd]) }.to raise_error(Html2rss::CLI::ErrorReporting::UsageError)
    end

    it 'exits under THOR_DEBUG=0' do
      stub_const('ENV', ENV.to_h.merge('THOR_DEBUG' => '0'))
      expect { described_class.start(%w[nosuchcmd]) }.to raise_error(SystemExit).and output(/nosuchcmd/).to_stderr
    end

    it 'exits with config debug false' do
      expect { described_class.start(%w[nosuchcmd], debug: false) }
        .to raise_error(SystemExit).and output(/nosuchcmd/).to_stderr
    end

    it 'raises the error with config debug instead of exiting' do
      expect { described_class.start(%w[nosuchcmd], debug: true) }
        .to raise_error(Html2rss::CLI::ErrorReporting::UsageError)
    end

    it 'exits 0 quietly when the output pipe closes', :aggregate_failures do
      allow(Html2rss::CLI::Validate).to receive(:run).and_raise(Errno::EPIPE)
      expect { described_class.start(%w[validate x.yml]) }
        .to raise_error(SystemExit) { |error| expect(error.status).to eq(0) }
    end
  end

  describe 'JSON errors',
           mutant_expression: %w[Html2rss::CLI::ErrorReporting* Html2rss::CLI::ErrorReporting::Start#start] do
    let(:unresolvable) { Html2rss::RequestService::UnresolvableHost.new('nonexistent.invalid') }

    def envelope(code, message) = "#{JSON.generate(error: { code:, message: })}\n"

    it 'prints a usage error as one JSON object on stderr and exits 2', :aggregate_failures do
      expect { described_class.start(%w[feeds --json --bogus]) }
        .to raise_error(SystemExit) { |error| expect(error.status).to eq(2) }
        .and output('').to_stdout
        .and output(envelope('usage', "Unknown switches \"--bogus\"\nRun 'html2rss help feeds' for usage.")).to_stderr
    end

    [%w[--json], %w[--format json], %w[--format=json]].each do |flag|
      it "prints a gem error under `inspect #{flag.join(' ')}` with its kind and exits 1", :aggregate_failures do
        allow(Html2rss).to receive(:inspect).and_raise(unresolvable)

        expect { described_class.start(['inspect', 'https://nonexistent.invalid/', *flag]) }
          .to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
          .and output('').to_stdout
          .and output(envelope('unresolvable_host', unresolvable.message)).to_stderr
      end
    end

    it 'codes a CLI error without a kind as other' do
      allow(Html2rss::Curation::Recon).to receive(:batch).and_return([recon_defer])
      expect { described_class.start(%w[recon https://a.test/ --verdict BUILD --json]) }
        .to raise_error(SystemExit)
        .and output(envelope('other', 'No results matched verdict BUILD')).to_stderr
    end

    it 'prints an unexpected error as an internal envelope and exits 1', :aggregate_failures do
      allow(Html2rss).to receive(:inspect).and_raise(RuntimeError, 'bug')

      expect { described_class.start(%w[inspect https://a.test/ --json]) }
        .to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
        .and output('').to_stdout
        .and output(envelope('internal', 'bug')).to_stderr
    end

    it 'keeps the backtrace of an unexpected error in plain mode' do
      allow(Html2rss).to receive(:inspect).and_raise(RuntimeError, 'bug')

      expect { described_class.start(%w[inspect https://a.test/]) }.to raise_error(RuntimeError, 'bug')
    end

    it 'keeps the backtrace of a ContractError in JSON mode' do
      allow(Html2rss).to receive(:inspect).and_raise(Html2rss::ContractError, 'broken')

      expect { described_class.start(%w[inspect https://a.test/ --json]) }.to raise_error(Html2rss::ContractError)
    end

    it 're-raises an unexpected error under THOR_DEBUG=1 in JSON mode' do
      stub_const('ENV', ENV.to_h.merge('THOR_DEBUG' => '1'))
      allow(Html2rss).to receive(:inspect).and_raise(RuntimeError, 'bug')

      expect { described_class.start(%w[inspect https://a.test/ --json]) }.to raise_error(RuntimeError, 'bug')
    end

    it 'reports an unreadable --file as one envelope', :aggregate_failures do
      expect { described_class.start(%w[recon --file /nonexistent/list.txt --json]) }
        .to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
        .and output('').to_stdout
        .and output(envelope('other', 'Cannot read /nonexistent/list.txt: No such file or directory')).to_stderr
    end

    it 'reports an unreadable --file in plain mode without a backtrace' do
      expect { described_class.start(%w[inspect --file /nonexistent/list.txt]) }
        .to raise_error(SystemExit)
        .and output("Cannot read /nonexistent/list.txt: No such file or directory\n").to_stderr
    end

    it 'keeps plain mode plain', :aggregate_failures do
      allow(Html2rss).to receive(:inspect).and_raise(unresolvable)

      expect { described_class.start(%w[inspect https://nonexistent.invalid/]) }
        .to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
        .and output("#{unresolvable.message}\n").to_stderr
    end

    it 'keeps a failed test --json a result: JSON on stdout, plain message, exit 1', :aggregate_failures do
      allow(Html2rss).to receive(:test).and_return(failed_test_result)

      expect { described_class.start(%w[test channel:5 --json]) }
        .to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
        .and output("#{JSON.pretty_generate(failed_test_result.to_h)}\n").to_stdout
        .and output("Configuration schema validation failed\n").to_stderr
    end
  end

  describe 'global --quiet and --verbose' do
    let(:baseline) { Html2rss.logger.level }
    let(:levels) { [] }

    before do
      baseline
      allow(Html2rss).to receive(:feeds) { [].tap { levels << Html2rss.logger.level } }
      allow(Html2rss::CLI::Validate).to receive(:run) { levels << Html2rss.logger.level }
    end

    it 'accepts --quiet on any command and logs errors only while it runs', :aggregate_failures do
      expect { run_cli(%w[feeds --json --quiet]) }.to output(/"total": 0/).to_stdout
      expect([levels, Html2rss.logger.level]).to eq([[Logger::ERROR], baseline])
    end

    it 'applies a --quiet given before the command', :aggregate_failures do
      expect { run_cli(%w[--quiet feeds --json]) }.to output(/"total": 0/).to_stdout
      expect(levels).to eq([Logger::ERROR])
    end

    it 'runs the command after a leading -q instead of showing help', :aggregate_failures do
      expect { run_any(%w[-q apply f.yml]) }.to output('').to_stdout
                                                          .and output("YAML must deserialize to a Hash\n").to_stderr
    end

    it 'logs debug diagnostics with --verbose', :aggregate_failures do
      expect { run_cli(%w[feeds --verbose]) }.to output.to_stdout
      expect([levels, Html2rss.logger.level]).to eq([[Logger::DEBUG], baseline])
    end

    [%w[feeds --json], %w[feeds --json --no-quiet], %w[feeds --json --no-verbose]].each do |argv|
      it "keeps the log level for `#{argv.join(' ')}`", :aggregate_failures do
        expect { run_cli(argv) }.to output.to_stdout
        expect(levels).to eq([baseline])
      end
    end

    it 'leaves the arguments of a command that Thor invokes by name untouched' do
      described_class.new.invoke(:validate, %w[-q])
      expect(levels).to eq([baseline])
    end

    it 'keeps the log level of validate -q, which owns its quiet option' do
      run_cli(%w[validate -q example.yml])
      expect(levels).to eq([baseline])
    end
  end

  describe 'stdin forms the help advertises', mutant_expression: %w[Html2rss::CLI] do
    let(:yaml) { "channel:\n  url: https://example.com/\nauto_source: {}\n" }
    let(:candidates) { ["https://a.test/1\n", "# skip\n", "slug\thttps://a.test/2\n"] }
    let(:urls) { %w[https://a.test/1 https://a.test/2] }
    let(:batch) { instance_double(Html2rss::Curation::Batch::BatchResult, results: []) }

    before do
      allow($stdin).to receive_messages(readlines: candidates, read: yaml, tty?: false)
      allow(File).to receive(:readlines).and_call_original
      allow(File).to receive(:readlines).with('/dev/stdin').and_return(candidates)
      allow(Html2rss).to receive(:batch_inspect).and_return(batch)
      allow(Html2rss::Curation::Recon).to receive(:batch).and_return([])
    end

    [%w[inspect --json -- -], %w[inspect --file /dev/stdin]].each do |argv|
      it "reads the candidate list for `#{argv.join(' ')}`", :aggregate_failures do
        expect { run_cli(argv) }.to output(anything).to_stdout
        expect(Html2rss).to have_received(:batch_inspect).with(urls, strategy: :auto)
      end
    end

    [%w[recon --verdict BUILD --url-only -- -], %w[recon --file /dev/stdin --format tsv]].each do |argv|
      it "probes the candidate list for `#{argv.join(' ')}`", :aggregate_failures do
        expect { run_cli(argv) }.to output(anything).to_stdout
        expect(Html2rss::Curation::Recon).to have_received(:batch).with(urls, anything)
      end
    end

    { %w[test] => nil, %w[test --json -- -] => nil, %w[test --json -- - my_feed] => 'my_feed' }.each do |argv, feed|
      it "tests the config on stdin for `#{argv.join(' ')}`", :aggregate_failures do
        allow(Html2rss).to receive(:test).and_return(failed_test_result.with(success: true, failure_kind: nil))
        expect { run_cli(argv) }.to output.to_stdout
        expect(Html2rss).to have_received(:test).with(yaml, feed, any_args)
      end
    end

    [%w[apply], %w[apply --format jsonfeed -- -]].each do |argv|
      it "builds the feed from stdin for `#{argv.join(' ')}`", :aggregate_failures do
        feed = instance_double(Html2rss::Curation::Apply::Result, empty?: false, to_rss: '<rss/>', to_json_feed: {})
        allow(Html2rss).to receive(:apply).and_return(feed)
        expect { run_cli(argv) }.to output.to_stdout
        expect(Html2rss).to have_received(:apply).with(include(channel: include(url: 'https://example.com/')), any_args)
      end
    end

    [%w[validate], %w[validate -- -]].each do |argv|
      it "validates the config on stdin for `#{argv.join(' ')}`" do
        expect { run_cli(argv) }.to output(/Configuration is valid/).to_stdout
      end
    end

    it 'advertises no bare - in any help text' do
      texts = described_class.commands.values.map { "#{_1.description}\n#{_1.long_description}" }
      expect(texts.grep(/(?<!--) -(?=\s|$)/)).to be_empty
    end
  end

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
    parser = Thor::Options.new(described_class.class_options.merge(command.options))
    parser.parse(args)
    parser.check_unknown!
    excess_arguments(command, parser.remaining)
  end

  # The command an example names, through the CLI's aliases (+-v+, +feed+).
  def example_command(name) = described_class.all_commands.fetch(described_class.map.fetch(name, name).to_s)

  def excess_arguments(command, positional)
    parameters = described_class.instance_method(command.name).parameters
    return [] if parameters.any? { _1.first == :rest }

    positional.drop(parameters.count { %i[req opt].include?(_1.first) })
  end

  describe 'help' do
    described_class.commands.each_key do |name|
      it "shows examples for #{name}" do
        expect { run_cli([name, '--help']) }.to output(/Examples:\n.*\$ html2rss #{name}/m).to_stdout
      end

      it "has help examples for #{name} that parse as written" do
        expect(example_commands(help_text(name)).flat_map { parse_example(_1) }).to be_empty
      end
    end

    { %w[inspect --help] => 'inspect', %w[feed -h] => 'apply', %w[recon x --help] => 'recon',
      %w[-v --help] => 'version', %w[insp --help] => 'inspect', %w[-q feeds --help] => 'feeds',
      %w[-q help feeds] => 'feeds' }.each do |argv, name|
      it "shows the #{name} help for `#{argv.join(' ')}` instead of running it" do
        expect { run_cli(argv) }.to output(/Usage:\n  \S+ #{name}.*Examples:/m).to_stdout
      end
    end

    it 'keeps a -h after -- as an argument' do
      expect { run_any(%w[test -- -h]) }.to output(satisfy { !_1.include?('Usage:') }).to_stdout
                                                                                      .and output(anything).to_stderr
    end

    [[], %w[--help], %w[-h], %w[-q help], %w[help -q], %w[-q --help], %w[help --quiet=true]].each do |argv|
      it "lists the commands for `html2rss #{argv.join(' ')}`" do
        expect { run_cli(argv) }.to output(/\ACommands:\n/).to_stdout
      end
    end

    it 'prints help once and in full under -q' do
      expect { run_cli(%w[-q help feeds]) }
        .to output(satisfy { _1.start_with?("Usage:\n") && _1.scan('[--json]').one? }).to_stdout
    end

    %w[validate test apply].each do |name|
      it "mentions stdin for #{name}" do
        expect { run_cli(['help', name]) }.to output(/stdin/).to_stdout
      end
    end
  end
end
