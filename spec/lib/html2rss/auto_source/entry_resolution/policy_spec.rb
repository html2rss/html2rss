# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::AutoSource::EntryResolution::Policy do
  let(:config) do
    instance_double(Html2rss::Config, auto_source: { entry_resolution: { enabled: true } }, selectors: nil)
  end
  let(:native) { Html2rss::AutoSource::Scraper::NativeFeed }
  let(:schema) { Html2rss::AutoSource::Scraper::Schema }
  let(:schema_article) { instance_double(Html2rss::Article, scraper: schema) }
  let(:native_article) { instance_double(Html2rss::Article, scraper: native) }

  it 'resolves when articles are below the floor' do
    expect(
      described_class.resolve?(config:, articles: [schema_article], surface_category: :listing)
    ).to be true
  end

  it 'skips blocked surfaces' do
    expect(
      described_class.resolve?(config:, articles: [], surface_category: :blocked_surface)
    ).to be false
  end

  it 'skips when auto_source is absent' do
    bare = instance_double(Html2rss::Config, auto_source: nil, selectors: nil)

    expect(described_class.resolve?(config: bare, articles: [schema_article], surface_category: :listing)).to be false
  end

  it 'skips when selectors are present' do
    config = instance_double(Html2rss::Config, auto_source: { entry_resolution: { enabled: true } },
                                               selectors: { items: {} })
    expect(
      described_class.resolve?(config:, articles: [], surface_category: :unsupported_surface)
    ).to be false
  end

  it 'skips when entry_resolution is disabled' do
    config = instance_double(Html2rss::Config,
                             auto_source: { entry_resolution: { enabled: false } }, selectors: nil)
    expect(
      described_class.resolve?(config:, articles: [], surface_category: :unsupported_surface)
    ).to be false
  end

  it 'probes with one article fewer than the floor' do
    articles = Array.new(9) { schema_article }

    expect(described_class.resolve?(config:, articles:, surface_category: :listing)).to be true
  end

  it 'does not probe once the floor is reached' do
    articles = Array.new(10) { schema_article }

    expect(described_class.resolve?(config:, articles:, surface_category: :listing)).to be false
  end

  it 'does not probe a weak surface that yielded enough items' do
    articles = Array.new(10) { schema_article }

    expect(described_class.resolve?(config:, articles:, surface_category: :high_entropy_surface)).to be false
  end

  it 'does not probe a NativeFeed-only extract that yielded enough items' do
    articles = Array.new(10) { native_article }

    expect(described_class.resolve?(config:, articles:, surface_category: :listing)).to be false
  end

  it 'never probes a config with selectors, however few items it yielded' do
    with_selectors = instance_double(Html2rss::Config, auto_source: { entry_resolution: { enabled: true } },
                                                       selectors: { items: {} })

    expect(described_class.resolve?(config: with_selectors, articles: [], surface_category: :listing)).to be false
  end

  it 'raises when articles is not an Array' do
    expect do
      described_class.resolve?(config:, articles: nil, surface_category: :listing)
    end.to raise_error(Html2rss::AutoSource::EntryResolution::InvalidError, 'articles must be an Array')
  end

  it 'raises when articles is a truthy non-array' do
    expect do
      described_class.resolve?(config:, articles: 'no', surface_category: :listing)
    end.to raise_error(Html2rss::AutoSource::EntryResolution::InvalidError, 'articles must be an Array')
  end
end
