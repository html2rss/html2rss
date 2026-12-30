# frozen_string_literal: true

require 'climate_control'
require 'tmpdir'

RSpec.describe Html2rss::CLI, '#feeds',
               mutant_expression: %w[Html2rss::CLI#feeds Html2rss::CLI#remove Html2rss::CLI#confirm_remove!] do
  let(:dir) { Dir.mktmpdir('html2rss-cli-feeds-directory') }
  let(:config_file) { File.join(dir, 'in.yml') }
  let(:feeds_dir) { File.join(dir, 'registry') }
  let(:run) do
    lambda do |*args|
      ClimateControl.modify(HTML2RSS_FEEDS_DIR: feeds_dir) { capture_cli.call(args) }
    end
  end
  let(:capture_cli) do
    lambda do |args|
      out = StringIO.new
      err = StringIO.new
      original = [$stdout, $stderr]
      $stdout = out
      $stderr = err
      described_class.start(args)
      [out.string, err.string]
    rescue SystemExit => error
      raise "html2rss #{args.join(' ')} exited with status #{error.status}"
    ensure
      $stdout, $stderr = original
    end
  end

  before do
    allow($stdin).to receive(:tty?).and_return(false)
    File.write(config_file, <<~YAML)
      channel: { url: 'https://example.com/news', title: Example News }
      strategy: default
      selectors:
        items: { selector: article, enhance: false }
        title: { selector: h1 }
        url: { selector: a, extractor: href }
    YAML
    response = Html2rss::RequestService::Response.new(
      body: '<html><body><article><a href="/n/item"><h1>Harbor reopens</h1></a></article></body></html>',
      url: Html2rss::Url.from_absolute('https://example.com/news'),
      headers: { 'content-type' => 'text/html' }, status: 200
    )
    allow(Html2rss::RequestService).to receive(:execute) { |ctx, **| ctx.budget.consume! && response }
  end

  after { FileUtils.remove_entry(dir) }

  it 'saves with --save and says so on stderr' do
    expect(run.call('apply', config_file, '--save').last).to include('Saved example.com/news')
  end

  it 'lists as text and JSON', :aggregate_failures do
    run.call('apply', config_file, '--save')

    expect(run.call('feeds').first).to include("example.com/news\thttps://example.com/news\tExample News")
    expect(JSON.parse(run.call('feeds', '--json').first))
      .to include('total' => 1, 'feeds' => [include('id' => 'example.com/news')])
  end

  it 'removes a saved feed', :aggregate_failures do
    run.call('apply', config_file, '--save')

    expect(run.call('remove', 'example.com/news', '--yes').first).to include('Removed example.com/news')
    expect(run.call('feeds').first).to include('No saved feeds.')
  end

  it 'removes with -y', :aggregate_failures do
    run.call('apply', config_file, '--save')

    expect(run.call('remove', 'example.com/news', '-y').first).to include('Removed example.com/news')
  end

  it 'refuses to remove without --yes when stdin is not a terminal, exit 2', :aggregate_failures do
    allow(Thor::LineEditor).to receive(:readline).and_return('y')
    run.call('apply', config_file, '--save')

    expect { run.call('remove', 'example.com/news') }.to raise_error(/exited with status 2/)
    expect(run.call('feeds').first).to include('example.com/news')
    expect(Thor::LineEditor).not_to have_received(:readline)
  end

  it 'asks for --yes before it looks the id up' do
    ClimateControl.modify(HTML2RSS_FEEDS_DIR: nil) do
      expect { described_class.start(%w[remove x]) }.to raise_error(SystemExit)
        .and output("Not removed: x needs confirmation. Run 'html2rss remove x --yes' to remove it.\n").to_stderr
    end
  end

  context 'with stdin on a terminal' do
    before do
      allow($stdin).to receive(:tty?).and_return(true)
      run.call('apply', config_file, '--save')
    end

    it 'removes after a yes', :aggregate_failures do
      allow(Thor::LineEditor).to receive(:readline).and_return('y')

      expect(run.call('remove', 'example.com/news').first).to include('Removed example.com/news')
      expect(Thor::LineEditor).to have_received(:readline).with('Remove example.com/news? [y/N] ', anything)
    end

    it 'keeps the feed and exits 2 after a no', :aggregate_failures do
      allow(Thor::LineEditor).to receive(:readline).and_return('')

      expect { run.call('remove', 'example.com/news') }.to raise_error(/exited with status 2/)
      expect(run.call('feeds').first).to include('example.com/news')
    end
  end

  [%w[feeds], %w[remove x --yes], %w[apply CONFIG --save]].each do |args|
    it "exits 1 with guidance for #{args.first} when the directory is unset", :aggregate_failures do
      ClimateControl.modify(HTML2RSS_FEEDS_DIR: nil) do
        expect { described_class.start(args.map { _1 == 'CONFIG' ? config_file : _1 }) }
          .to raise_error(SystemExit) { expect(_1.status).to eq(1) }.and output(/HTML2RSS_FEEDS_DIR/).to_stderr
      end
    end
  end

  it 'exits non-zero when --id is given without --save' do
    expect { described_class.start(['apply', config_file, '--id', 'x']) }
      .to raise_error(SystemExit).and output(/need save/).to_stderr
  end

  it 'fails on a collision unless --force', :aggregate_failures do
    run.call('apply', config_file, '--save')

    expect { run.call('apply', config_file, '--save') }.to raise_error(/exited with status 1/)
    expect { run.call('apply', config_file, '--save', '--force') }.not_to raise_error
  end
end
