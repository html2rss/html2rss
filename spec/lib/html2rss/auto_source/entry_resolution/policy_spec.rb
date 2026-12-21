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

  def schema(count) = Array.new(count) { schema_article }
  def native(count) = Array.new(count) { native_article }

  context 'with a plain listing surface (a category, tag or section page)' do
    it 'keeps a page of 5 or 12 items without any search, so a site-wide feed cannot replace it' do
      expect([plan(schema(5)), plan(schema(9)), plan(schema(12))]).to eq([nil, nil, nil])
    end

    it 'searches fully below 3 items, or nothing' do
      expect([plan([]), plan(schema(2))]).to eq(%i[full full])
    end

    it 'searches fully below the floor when feed items are the majority' do
      expect([plan([native_article, schema_article]), plan([*native(5), *schema(4)])]).to eq(%i[full full])
    end

    it 'does not search a feed minority of 3 or more items' do
      expect(plan([native_article, *schema(3)])).to be_nil
    end

    it 'does not search at the floor when feed items are among them' do
      expect([plan([*native(5), *schema(5)]), plan(native(10))]).to eq([nil, nil])
    end

    it 'does not assess the page when the item count already settles the answer' do
      plan(native(10))

      expect(Html2rss::AutoSource::Assessment).not_to have_received(:surface_category_for)
    end
  end

  context 'with a weak surface' do
    let(:surface) { :high_entropy_surface }

    it 'searches fully with one article fewer than the floor' do
      expect(plan(schema(9))).to eq(:full)
    end

    it 'probes only the feed slot at the floor when no item came from the site feed' do
      expect(plan(schema(10))).to eq(:feed)
    end

    it 'does not search a page that yielded feed items at the floor' do
      expect([plan(native(10)), plan([native_article, *schema(9)])]).to eq([nil, nil])
    end
  end

  # The rule never adds a search: whatever it plans, the earlier trigger (few items, weak surface or a
  # NativeFeed majority) held.
  describe 'against the earlier trigger' do
    def earlier_trigger?(articles, surface)
      native = articles.count { _1.scraper == Html2rss::AutoSource::Scraper::NativeFeed }
      weak = Html2rss::AutoSource::SurfaceCategory[surface].weak?
      articles.size < 3 || weak || (articles.any? && native * 2 >= articles.size)
    end

    def mixed(count, share)
      natives = (count * share).floor
      [*native(natives), *schema(count - natives)]
    end

    def violation?(count, share, name)
      allow(Html2rss::AutoSource::Assessment).to receive(:surface_category_for).and_return(name)
      plan(mixed(count, share)) && !earlier_trigger?(mixed(count, share), name)
    end

    it 'plans a search only where the earlier trigger searched' do
      surfaces = %i[listing app_shell high_entropy_surface unsupported_surface blocked_surface]
      cases = [0, 1, 2, 3, 5, 9, 10, 12, 30].product([0, 0.25, 0.5, 1], surfaces)

      expect(cases.select { violation?(*_1) }).to be_empty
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
