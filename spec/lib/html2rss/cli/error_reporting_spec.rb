# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::CLI::ErrorReporting do
  let(:host) do
    Class.new do
      def invoke_command(command, *)
        raise @error if command == :x

        :ok
      end

      def initialize(error) = @error = error
    end.prepend(described_class)
  end

  def report(error)
    host.new(error).invoke_command(:x)
  end

  describe '.argv_options' do
    {
      %w[feeds --json] => true,
      %w[inspect u --format json] => true,
      %w[inspect u --format=json] => true,
      %w[feeds --bogus --json] => true,
      %w[recon u --format json --format tsv] => false,
      %w[inspect u --format] => false,
      %w[test -- --json --format json] => false,
      %w[feeds --no-json] => false,
      %w[feeds --json=false] => false,
      %w[inspect http://h/?q=--json] => false,
      %w[inspect http://h/?--format=json] => false
    }.each do |argv, json|
      it "reads JSON mode #{json} from `#{argv.join(' ')}`" do
        expect(described_class.json_mode?(described_class.argv_options(argv))).to be(json)
      end
    end

    it 'leaves the argv untouched' do
      argv = %w[feeds --json]
      described_class.argv_options(argv)
      expect(argv).to eq(%w[feeds --json])
    end
  end

  describe '.json_mode?' do
    [[{ json: true }, true], [{ format: 'json' }, true], [{ json: false, format: 'tsv' }, false], [{}, false]]
      .each do |opts, expected|
        it "is #{expected} for #{opts}" do
          expect(described_class.json_mode?(opts)).to be(expected)
        end
      end
  end

  describe '.report' do
    it 'returns the plain message outside JSON mode' do
      expect(described_class.report(Thor::Error.new('boom'), json: false)).to eq('boom')
    end

    it 'returns the envelope in JSON mode' do
      expect(described_class.report(Thor::Error.new('boom'), json: true))
        .to eq('{"error":{"code":"other","message":"boom"}}')
    end

    it 'keeps a Verdict plain in JSON mode' do
      expect(described_class.report(described_class::Verdict.new('failed'), json: true)).to eq('failed')
    end
  end

  describe '.envelope' do
    it 'codes a Failure by its code' do
      expect(described_class.envelope(described_class::Failure.new('gone.', code: :empty)))
        .to eq('{"error":{"code":"empty","message":"gone."}}')
    end

    it 'codes a usage error as usage and anything else as other', :aggregate_failures do
      expect(described_class.envelope(described_class::UsageError.new('bad.'))).to include('"code":"usage"')
      expect(described_class.envelope(Thor::Error.new('x'))).to include('"code":"other"')
    end

    it 'codes an error that is not a Thor::Error as internal' do
      expect(described_class.envelope(Errno::ENOENT.new('x'))).to include('"code":"internal"')
    end
  end

  it 'codes a gem error by its kind', :aggregate_failures do
    expect { report(Html2rss::BlockedError.new('no')) }
      .to raise_error(described_class::Failure) { |raised| expect(raised.code).to eq(:blocked) }
  end

  it 're-raises a ContractError untouched', :aggregate_failures do
    error = Html2rss::ContractError.new('bug')

    expect { report(error) }.to(raise_error { |raised| expect(raised).to be(error) })
  end

  it 'turns a plain Html2rss::Error into a Thor::Error with its message', :aggregate_failures do
    expect { report(Html2rss::Error.new('boom')) }.to raise_error(Thor::Error) { |raised|
      expect(raised.message).to eq('boom')
    }
  end

  it 'prints the repeated containers of an empty extraction after the message' do
    outline = [{ selector: 'div.entry-header', count: 4, sample: 'Post 1' }]

    expect { report(Html2rss::NoItemsError.new(attempts: [], dom_outline: outline)) }
      .to raise_error(Thor::Error, /selectors\.\nRepeated containers on the page:\n  div\.entry-header x4 Post 1\z/)
  end

  it 'prints at most ten outline lines' do
    outline = (1..12).map { |i| { selector: "div.g-#{i}", count: 2, sample: 'x' } }

    expect(described_class.with_outline('boom', outline).lines.size).to eq(12)
  end

  it 'adds no outline block to an error without one' do
    expect(described_class.with_outline('boom', [])).to eq('boom')
  end

  it 'hints at --max-redirects for RedirectLimitReached' do
    expect { report(Html2rss::RequestService::RedirectLimitReached.new('too many')) }
      .to raise_error(Thor::Error, 'too many. HTTP redirects and meta refreshes share one budget; ' \
                                   'retry with higher --max-redirects or use the final URL directly.')
  end

  it 'hints at --max-requests for RequestBudgetExceeded' do
    expect { report(Html2rss::RequestService::RequestBudgetExceeded.new('budget')) }
      .to raise_error(Thor::Error, 'budget. retry with higher --max-requests or ' \
                                   'increase request.max_requests in config.')
  end
end
