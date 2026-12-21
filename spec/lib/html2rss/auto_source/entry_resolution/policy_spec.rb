# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::AutoSource::EntryResolution::Policy do
  let(:config) do
    instance_double(Html2rss::Config, auto_source: { entry_resolution: { enabled: true } }, selectors: nil)
  end
  let(:response) { instance_double(Html2rss::RequestService::Response) }
  let(:surface) { :listing }
  let(:schema_article) do
    instance_double(Html2rss::Article, scraper: Html2rss::AutoSource::Scraper::Schema)
  end
  let(:native_article) do
    instance_double(Html2rss::Article, scraper: Html2rss::AutoSource::Scraper::NativeFeed)
  end

  def plan(articles, config: self.config)
    described_class.plan(config:, articles:, response:)
  end

  before do
    allow(Html2rss::AutoSource::Assessment).to receive(:surface_category_for).with(response:).and_return(surface)
  end

  it 'searches fully with one article fewer than the floor' do
    expect(plan(Array.new(9) { schema_article })).to eq(:full)
  end

  it 'searches fully when nothing was extracted' do
    expect(plan([])).to eq(:full)
  end

  it 'searches fully below the floor even with feed items among them' do
    expect(plan([native_article, schema_article])).to eq(:full)
  end

  it 'probes only the feed slot at the floor when no item came from the site feed' do
    expect(plan(Array.new(10) { schema_article })).to eq(:feed)
  end

  it 'does not search at the floor when feed items are among them' do
    expect(plan([native_article, *Array.new(9) { schema_article }])).to be_nil
  end

  it 'does not search a page of feed items at the floor' do
    expect(plan(Array.new(10) { native_article })).to be_nil
  end

  context 'with a weak surface' do
    let(:surface) { :high_entropy_surface }

    it 'plans as for any surface: enough items without feed items still get the feed slot only' do
      expect(plan(Array.new(10) { schema_article })).to eq(:feed)
    end

    it 'does not search a weak surface that yielded feed items' do
      expect(plan(Array.new(10) { native_article })).to be_nil
    end
  end

  context 'with a blocked surface' do
    let(:surface) { :blocked_surface }

    it 'never searches, whatever the items' do
      expect([plan([]), plan(Array.new(10) { schema_article })]).to eq([nil, nil])
    end
  end

  it 'does not assess the page when the item count already settles the answer' do
    plan(Array.new(10) { native_article })

    expect(Html2rss::AutoSource::Assessment).not_to have_received(:surface_category_for)
  end

  it 'never searches when auto_source is absent' do
    bare = instance_double(Html2rss::Config, auto_source: nil, selectors: nil)

    expect(plan([], config: bare)).to be_nil
  end

  it 'never searches a config with selectors, however few items it yielded' do
    with_selectors = instance_double(Html2rss::Config, auto_source: { entry_resolution: { enabled: true } },
                                                       selectors: { items: {} })

    expect(plan([], config: with_selectors)).to be_nil
  end

  it 'never searches when entry_resolution is disabled' do
    disabled = instance_double(Html2rss::Config, auto_source: { entry_resolution: { enabled: false } }, selectors: nil)

    expect(plan([], config: disabled)).to be_nil
  end

  it 'raises when articles is not an Array' do
    expect do
      plan(nil)
    end.to raise_error(Html2rss::AutoSource::EntryResolution::InvalidError, 'articles must be an Array')
  end

  it 'raises when articles is a truthy non-array' do
    expect do
      plan('no')
    end.to raise_error(Html2rss::AutoSource::EntryResolution::InvalidError, 'articles must be an Array')
  end
end
