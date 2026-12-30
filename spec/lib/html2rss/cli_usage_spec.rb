# frozen_string_literal: true

RSpec.describe Html2rss::CLI do
  describe 'version' do
    [%w[version], %w[--version], %w[-v]].each do |argv|
      it "prints the gem version for `#{argv.join(' ')}`" do
        expect { described_class.start(argv) }.to output("#{Html2rss::VERSION}\n").to_stdout
      end
    end
  end

  describe 'usage errors' do
    {
      %w[nosuchcmd] => "Run 'html2rss help' for the list of commands.",
      %w[inspect --bogus] => "Run 'html2rss help inspect' for usage.",
      %w[test --min-items abc] => "Run 'html2rss help test' for usage.",
      %w[remove] => "Run 'html2rss help remove' for usage.",
      %w[feed --bogus] => "Run 'html2rss help apply' for usage."
    }.each do |argv, hint|
      it "ends `#{argv.join(' ')}` with a help hint and exits 1", :aggregate_failures do
        expect { described_class.start(argv) }
          .to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
          .and output(/#{Regexp.escape(hint)}\n\z/).to_stderr
      end
    end

    it 'keeps runtime failures free of the usage hint' do
      expect { described_class.start(%w[doctor nosuchtype]) }
        .to raise_error(SystemExit)
        .and output("Unknown doctor type: nosuchtype. Supported: botasaurus\n").to_stderr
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
      expect { described_class.start(%w[feeds --json --quiet]) }.to output(/"total": 0/).to_stdout
      expect([levels, Html2rss.logger.level]).to eq([[Logger::ERROR], baseline])
    end

    it 'logs debug diagnostics with --verbose', :aggregate_failures do
      expect { described_class.start(%w[feeds --verbose]) }.to output.to_stdout
      expect([levels, Html2rss.logger.level]).to eq([[Logger::DEBUG], baseline])
    end

    it 'keeps the log level of validate -q, which owns its quiet option' do
      described_class.start(%w[validate -q example.yml])
      expect(levels).to eq([baseline])
    end
  end

  describe 'help' do
    described_class.commands.each_key do |name|
      it "shows examples for #{name}" do
        expect { described_class.start(['help', name]) }.to output(/Examples:\n.*\$ html2rss #{name}/m).to_stdout
      end
    end

    { %w[inspect --help] => 'inspect', %w[feed -h] => 'apply', %w[recon x --help] => 'recon' }.each do |argv, name|
      it "shows the #{name} help for `#{argv.join(' ')}` instead of running it" do
        expect { described_class.start(argv) }.to output(/Usage:\n  \S+ #{name}.*Examples:/m).to_stdout
      end
    end

    [%w[--help], %w[-h]].each do |argv|
      it "lists the commands for `#{argv.join}`" do
        expect { described_class.start(argv) }.to output(/\ACommands:\n/).to_stdout
      end
    end

    %w[validate test apply].each do |name|
      it "mentions stdin for #{name}" do
        expect { described_class.start(['help', name]) }.to output(/stdin/).to_stdout
      end
    end
  end
end
