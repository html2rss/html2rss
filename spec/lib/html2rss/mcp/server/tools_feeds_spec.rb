# frozen_string_literal: true

require 'climate_control'
require 'tmpdir'

RSpec.describe Html2rss::MCP::Server::Tools, '.feeds' do
  let(:dir) { Dir.mktmpdir('html2rss-mcp-inventory') }
  let(:tools) { described_class::TOOLS.to_h { [_1.name, _1.call] } }
  let(:config) do
    { channel: { title: 'Example News' }, strategy: :default,
      selectors: { items: { selector: 'article', enhance: false }, title: { selector: 'h1' },
                   url: { selector: 'a', extractor: 'href' } } }
  end
  let(:calls) do
    [-> { apply.call(save: true) }, -> { tools.fetch('feeds').call }, -> { tools.fetch('remove').call(id: 'x') }]
  end
  let(:apply) { ->(**args) { tools.fetch('apply').call(url: 'https://example.com/news', config:, **args) } }

  before do
    response = Html2rss::RequestService::Response.new(
      body: '<html><body><article><a href="/n/item"><h1>Harbor reopens</h1></a></article></body></html>',
      url: Html2rss::Url.from_absolute('https://example.com/news'),
      headers: { 'content-type' => 'text/html' }, status: 200
    )
    allow(Html2rss::RequestService).to receive(:execute) { |ctx, **| ctx.budget.consume! && response }
  end

  around { |example| ClimateControl.modify(HTML2RSS_REGISTRY_DIR: dir, &example) }

  after { FileUtils.remove_entry(dir) }

  it 'saves on apply and lists the saved wire shape', :aggregate_failures do
    applied = apply.call(save: true)

    saved = applied.payload[:saved]
    expect(saved).to include(id: 'example.com/news', url: 'https://example.com/news', directory: File.expand_path(dir))
    expect(tools.fetch('feeds').call.payload).to eq(feeds: [saved.except(:directory)], total: 1)
  end

  it 'removes a saved feed and lists nothing after', :aggregate_failures do
    saved = apply.call(save: true).payload[:saved].except(:directory)

    expect(tools.fetch('remove').call(id: 'example.com/news')).to have_attributes(ok: true, payload: { removed: saved })
    expect(tools.fetch('feeds').call.payload).to eq(feeds: [], total: 0)
  end

  it 'does not save unless asked' do
    expect(apply.call.payload).not_to include(:saved)
  end

  it 'fails a colliding save unless forced', :aggregate_failures do
    apply.call(save: true)

    expect { apply.call(save: true) }.to raise_error(Html2rss::Registry::LocalBundle::IdCollisionError)
    expect(apply.call(save: true, force: true).payload[:saved]).to include(id: 'example.com/news')
  end

  it 'saves under a caller id' do
    expect(apply.call(save: true, id: 'harbor').payload[:saved]).to include(id: 'harbor')
  end

  it 'raises the guidance for every inventory call when the directory is unset', :aggregate_failures do
    ClimateControl.modify(HTML2RSS_REGISTRY_DIR: nil) do
      calls.each { expect(&_1).to raise_error(Html2rss::Curation::LocalFeeds::NotConfiguredError) }
    end
  end

  it 'maps the unset-directory error to a stop envelope', :aggregate_failures do
    error = Html2rss::Curation::LocalFeeds::NotConfiguredError.new('Set HTML2RSS_REGISTRY_DIR.')
    failure = Html2rss::MCP::Outcome.from_error(error, tool: 'feeds')

    expect(failure).to have_attributes(ok: false, next_step: have_attributes(name: :stop))
    expect(failure.payload[:message]).to include('HTML2RSS_REGISTRY_DIR')
  end

  it 'maps an inventory error to a stop envelope that carries the message', :aggregate_failures do
    error = Html2rss::Registry::LocalBundle::IdCollisionError.new('Feed x already exists; pass force to replace it.')
    failure = Html2rss::MCP::Outcome.from_error(error, tool: 'apply')

    expect(failure).to have_attributes(ok: false, next_step: have_attributes(name: :stop))
    expect(failure.payload).to include(message: error.message)
  end

  it 'fails to remove an unknown id' do
    expect { tools.fetch('remove').call(id: 'nope') }.to raise_error(Html2rss::Registry::LocalBundle::UnknownIdError)
  end
end
