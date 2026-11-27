# frozen_string_literal: true

# rubocop:disable RSpec/ExampleLength

require 'rspec'

RSpec.describe Html2rss::AutoSource::Scraper do
  it { is_expected.to be_a(Module) }
  it { expect(described_class::SCRAPERS).to be_an(Array) }

  describe '::SCRAPER_TIERS' do
    it 'starts with NativeFeed before in-page structured scrapers' do
      expect(described_class::SCRAPER_TIERS.first).to eq(
        [Html2rss::AutoSource::Scraper::NativeFeed]
      )
    end

    it 'places structured scrapers in the second tier' do
      expect(described_class::SCRAPER_TIERS[1]).to include(
        Html2rss::AutoSource::Scraper::Schema,
        Html2rss::AutoSource::Scraper::JsonState
      )
    end

    it 'ends with SemanticHtml then Html' do
      expect(described_class::SCRAPER_TIERS.last(2)).to eq(
        [[Html2rss::AutoSource::Scraper::SemanticHtml], [Html2rss::AutoSource::Scraper::Html]]
      )
    end

    it 'prefixes DOCUMENT_SCRAPERS then flattens SCRAPER_TIERS into SCRAPERS' do
      expect(described_class::SCRAPERS).to eq(
        described_class::DOCUMENT_SCRAPERS + described_class::SCRAPER_TIERS.flatten
      )
    end

    it 'registers NativeFeed for request sessions' do
      expect(described_class::REQUEST_SESSION_SCRAPERS).to include(
        Html2rss::AutoSource::Scraper::NativeFeed
      )
    end
  end

  describe '::CORROBORATED_SCRAPERS' do
    it 'is the in-page structured tier plus the JSON document scraper' do
      expect(described_class::CORROBORATED_SCRAPERS)
        .to eq(Set[*described_class::SCRAPER_TIERS[1], *described_class::DOCUMENT_SCRAPERS])
    end

    it 'exempts publisher-declared and heuristic scrapers', :aggregate_failures do
      exempt = described_class::SCRAPERS - described_class::CORROBORATED_SCRAPERS.to_a

      expect(exempt).to contain_exactly(
        Html2rss::AutoSource::Scraper::NativeFeed, Html2rss::AutoSource::Scraper::WordpressApi,
        Html2rss::AutoSource::Scraper::Sitemap, Html2rss::AutoSource::Scraper::MetaOembed,
        Html2rss::AutoSource::Scraper::SemanticHtml, Html2rss::AutoSource::Scraper::Html
      )
      expect(described_class::CORROBORATED_SCRAPERS).to be_frozen
    end
  end

  describe 'scraper protocol' do
    described_class::SCRAPERS.each do |klass|
      describe klass.name do
        it 'declares its own request_slots (the base has no default to hide a miscount)', :aggregate_failures do
          expect(klass.singleton_methods(false)).to include(:request_slots)
          expect(klass.request_slots({})).to be_an(Integer)
        end

        it 'shares the Scraper::Base contract' do
          expect(klass).to be < Html2rss::AutoSource::Scraper::Base
        end
      end
    end
  end

  describe '.from(parsed_body, opts)' do
    context 'when suitable scraper is found' do
      let(:parsed_body) do
        Nokogiri::HTML('<html><body><article><a href="/article-1">Article 1</a></article></body></html>')
      end

      it 'returns an array of scrapers' do
        expect(described_class.from(parsed_body)).to be_an(Array)
      end
    end

    context 'when fallback html detection depends on relative links' do
      let(:parsed_body) do
        Nokogiri::HTML(<<~HTML)
          <html>
            <body>
              <section class="cards">
                <div class="card"><h2><a href="/news/launch-update">Launch update</a></h2></div>
                <div class="card"><h2><a href="/news/api-rollout">API rollout</a></h2></div>
              </section>
            </body>
          </html>
        HTML
      end

      let(:opts) do
        Html2rss::AutoSource::DEFAULT_CONFIG[:scraper].transform_values do |config|
          config.merge(enabled: false)
        end.merge(html: { enabled: true })
      end

      it 'still selects the html scraper' do
        expect(described_class.from(parsed_body, opts)).to eq([Html2rss::AutoSource::Scraper::Html])
      end
    end

    context 'when no suitable scraper is found' do
      let(:parsed_body) { Nokogiri::HTML('<html><body></body></html>') }

      it 'raises NoItemsError error' do
        expect { described_class.from(parsed_body) }
          .to raise_error(Html2rss::NoItemsError, /unsupported extraction surface for auto mode/)
      end
    end

    context 'when the document looks like an anti-bot interstitial' do
      let(:parsed_body) do
        Nokogiri::HTML(
          '<html><head><title>Just a moment...</title></head>' \
          '<body>Checking your browser before accessing example.com.</body></html>'
        )
      end

      it 'raises a blocked-surface categorized NoItemsError error', :aggregate_failures do
        expect { described_class.from(parsed_body) }
          .to raise_error(Html2rss::NoItemsError) { |error|
            expect(error.surface_category).to eq(:blocked_surface)
            expect(error.message).to include('blocked surface likely (anti-bot or interstitial)')
          }
      end
    end

    context 'when the document looks like a client-rendered app shell' do
      let(:parsed_body) do
        Nokogiri::HTML(
          '<html><body><div id="root"></div><script src="/assets/app.js"></script></body></html>'
        )
      end

      it 'raises an app-shell categorized NoItemsError error', :aggregate_failures do
        expect { described_class.from(parsed_body) }
          .to raise_error(Html2rss::NoItemsError) { |error|
            expect(error.surface_category).to eq(:app_shell)
            expect(error.message).to include('app-shell surface detected')
          }
      end
    end

    context 'when the document is a dense high-entropy hub with no extractable articles' do
      let(:parsed_body) do
        links = Array.new(Html2rss::AutoSource::SurfaceCategory::HIGH_ENTROPY_MIN_ANCHORS) do |index|
          %(<a href="/dating/pad-#{index}">Pad #{index}</a>)
        end.join
        Nokogiri::HTML("<html><body>#{links}</body></html>")
      end

      it 'classifies the surface as high_entropy_surface', :aggregate_failures do
        category = Html2rss::AutoSource::SurfaceCategory.classify(parsed_body)

        expect(category).to eq(:high_entropy_surface)
        expect(Html2rss::AutoSource::SurfaceCategory::MESSAGES.fetch(category))
          .to include('listing/update URL')
      end
    end

    context 'when the app shell has long script/style content' do
      let(:parsed_body) do
        html = '<html><body><div id="root"></div>' \
               "<script>#{'x' * 1_000}</script>" \
               "<style>#{'y' * 1_000}</style></body></html>"
        Nokogiri::HTML(
          html
        )
      end

      it 'still classifies as app_shell by measuring only visible text', :aggregate_failures do
        expect { described_class.from(parsed_body) }
          .to raise_error(Html2rss::NoItemsError) { |error|
            expect(error.surface_category).to eq(:app_shell)
            expect(error.message).to include('app-shell surface detected')
          }
      end
    end
  end

  describe '.name_for' do
    it 'drops the Html2rss and Scraper namespaces and names no scraper as an empty string', :aggregate_failures do
      expect(described_class.name_for(Html2rss::AutoSource::Scraper::Schema)).to eq('AutoSource::Schema')
      expect(described_class.name_for(Html2rss::Selectors)).to eq('Selectors')
      expect(described_class.name_for(nil)).to eq('')
    end
  end

  describe '.build_instance' do
    let(:parsed_body) do
      Nokogiri::HTML('<html><body><article><a href="/article-1">Article 1</a></article></body></html>')
    end
    let(:url) { Html2rss::Url.from_absolute('https://example.com') }
    let(:opts) do
      Html2rss::AutoSource::DEFAULT_CONFIG[:scraper].transform_values do |config|
        config.merge(enabled: false)
      end.merge(
        semantic_html: { enabled: true },
        html: { enabled: true }
      )
    end
    let(:document) { Html2rss::Html::SST::Normalizer.call(parsed_body, vocabulary: all_scope) }
    let(:link_resolver) { Html2rss::AutoSource::Scoring::LinkResolver.new(url) }

    it 'reuses the provided Html::SST::Document without re-normalizing' do # rubocop:disable RSpec/ExampleLength
      shared_document = document
      allow(Html2rss::Html::SST::Normalizer).to receive(:call)

      described_class::HEURISTIC_SCRAPERS.each do |klass|
        instance = described_class.build_instance(klass,
                                                  described_class::Context.new(parsed_body:, opts:, clock: clock_for, url:,
                                                                               document: shared_document))
        instance.extractable?
      end

      expect(Html2rss::Html::SST::Normalizer).not_to have_received(:call)
    end

    it 'reuses the provided LinkResolver without constructing another' do # rubocop:disable RSpec/ExampleLength
      shared_resolver = link_resolver
      allow(Html2rss::AutoSource::Scoring::LinkResolver).to receive(:new)

      described_class::HEURISTIC_SCRAPERS.each do |klass|
        instance = described_class.build_instance(klass,
                                                  described_class::Context.new(parsed_body:, opts:, clock: clock_for, url:, document:,
                                                                               link_resolver: shared_resolver))
        instance.extractable?
      end

      expect(Html2rss::AutoSource::Scoring::LinkResolver).not_to have_received(:new)
    end
  end

  describe '.heuristic_tier?' do
    it 'is true for tiers that contain a heuristic scraper', :aggregate_failures do
      expect(described_class.heuristic_tier?([described_class::SemanticHtml])).to be(true)
      expect(described_class.heuristic_tier?([described_class::Schema, described_class::Html])).to be(true)
    end

    it 'is false for tiers without heuristic scrapers', :aggregate_failures do
      expect(described_class.heuristic_tier?([described_class::Schema, described_class::Microdata])).to be(false)
      expect(described_class.heuristic_tier?([])).to be(false)
    end
  end

  describe '.from(parsed_body, opts) enablement' do
    let(:parsed_body) do
      Nokogiri::HTML(<<~HTML)
        <html><body><section class="cards">
          <div class="card"><h2><a href="/news/launch-update">Launch update</a></h2></div>
          <div class="card"><h2><a href="/news/api-rollout">API rollout</a></h2></div>
        </section></body></html>
      HTML
    end

    it 'raises when every scraper is disabled in opts' do
      opts = Html2rss::AutoSource::DEFAULT_CONFIG[:scraper].transform_values { |config| config.merge(enabled: false) }

      expect { described_class.from(parsed_body, opts) }
        .to raise_error(Html2rss::NoItemsError, /unsupported extraction surface/)
    end

    it 'ignores scrapers whose options are absent from opts' do
      expect(described_class.from(parsed_body, { html: { enabled: true } }))
        .to eq([Html2rss::AutoSource::Scraper::Html])
    end
  end

  describe '.build_instance enablement and construction' do
    let(:parsed_body) do
      Nokogiri::HTML('<html><body><article><a href="/article-1">Article 1</a></article></body></html>')
    end
    let(:url) { Html2rss::Url.from_absolute('https://example.com') }
    let(:document) { Html2rss::Html::SST::Normalizer.call(parsed_body, vocabulary: all_scope) }
    let(:resolver) { Html2rss::AutoSource::Scoring::LinkResolver.new(url) }

    it 'returns nil when the scraper is disabled or missing from opts', :aggregate_failures do
      expect(described_class.build_instance(described_class::Schema,
                                            described_class::Context.new(parsed_body:, opts: {}, clock: clock_for,
                                                                         url:))).to be_nil
      expect(
        described_class.build_instance(described_class::Schema,
                                       described_class::Context.new(parsed_body:, opts: { schema: { enabled: false } },
                                                                    clock: clock_for, url:))
      ).to be_nil
    end

    it 'returns nil for heuristic scrapers when no shared document is given' do
      opts = { semantic_html: { enabled: true } }

      expect(described_class.build_instance(described_class::SemanticHtml,
                                            described_class::Context.new(parsed_body:, opts:, clock: clock_for,
                                                                         url:))).to be_nil
    end

    it 'passes the document, link resolver and scraper options to heuristic scrapers', :aggregate_failures do
      allow(described_class::SemanticHtml).to receive(:new).and_return(:semantic)
      opts = { semantic_html: { enabled: true, max: 3 } }
      clock = clock_for('Europe/Berlin')

      result = described_class.build_instance(described_class::SemanticHtml,
                                              described_class::Context.new(parsed_body:, opts:, clock:, url:, document:,
                                                                           link_resolver: resolver))

      expect(result).to eq(:semantic)
      expect(described_class::SemanticHtml).to have_received(:new)
        .with(parsed_body, url:, document:, link_resolver: resolver, clock:, max: 3)
    end

    it 'omits link_resolver for heuristic scrapers when none is given' do
      allow(described_class::Html).to receive(:new).and_return(:html)
      opts = { html: { enabled: true } }

      described_class.build_instance(described_class::Html,
                                     described_class::Context.new(parsed_body:, opts:, clock: clock_for, url:,
                                                                  document:))

      expect(described_class::Html).to have_received(:new).with(parsed_body, url:, document:, clock: clock_for)
    end

    it 'passes request_session only to request-session scrapers', :aggregate_failures do
      allow(described_class::NativeFeed).to receive(:new).and_return(:feed)
      allow(described_class::Schema).to receive(:new).and_return(:schema)
      opts = { native_feed: { enabled: true }, schema: { enabled: true } }

      described_class.build_instance(described_class::NativeFeed,
                                     described_class::Context.new(parsed_body:, opts:, clock: clock_for, url:,
                                                                  request_session: :session))
      described_class.build_instance(described_class::Schema,
                                     described_class::Context.new(parsed_body:, opts:, clock: clock_for, url:,
                                                                  request_session: :session))

      expect(described_class::NativeFeed).to have_received(:new).with(parsed_body, url:, request_session: :session)
      expect(described_class::Schema).to have_received(:new).with(parsed_body, url:)
    end

    it 'passes the raw body only to Sitemap', :aggregate_failures do
      allow(described_class::Sitemap).to receive(:new).and_return(:sitemap)
      opts = { sitemap: { enabled: true } }

      described_class.build_instance(described_class::Sitemap,
                                     described_class::Context.new(parsed_body:, opts:, clock: clock_for, url:, body: '<urlset/>',
                                                                  request_session: :session))

      expect(described_class::Sitemap).to have_received(:new)
        .with(parsed_body, url:, request_session: :session, body: '<urlset/>')
    end

    it 'defaults captured_responses to an empty array for XhrArticles' do
      allow(described_class::XhrArticles).to receive(:new).and_return(:xhr)

      opts = { xhr_articles: { enabled: true } }

      described_class.build_instance(described_class::XhrArticles,
                                     described_class::Context.new(parsed_body:, opts:, clock: clock_for, url:))

      expect(described_class::XhrArticles).to have_received(:new).with(parsed_body, url:, captured_responses: [])
    end

    it 'passes captured responses only to XhrArticles' do
      allow(described_class::XhrArticles).to receive(:new).and_return(:xhr)
      captured = [{ 'items' => [] }]
      opts = { xhr_articles: { enabled: true } }

      described_class.build_instance(described_class::XhrArticles,
                                     described_class::Context.new(parsed_body:, opts:, clock: clock_for, url:,
                                                                  captured_responses: captured))

      expect(described_class::XhrArticles).to have_received(:new).with(parsed_body, url:, captured_responses: captured)
    end
  end

  describe '.no_scraper_found_for' do
    it 'builds a NoItemsError carrying the classified category', :aggregate_failures do
      error = described_class.no_scraper_found_for(Nokogiri::HTML('<html><body></body></html>'))

      expect(error).to be_a(Html2rss::NoItemsError)
      expect(error.surface_category).to eq(:unsupported_surface)
    end

    it 'uses the raw body for blocked-surface classification' do
      interstitial = '<html><head><title>Just a moment...</title></head>' \
                     '<body>Checking your browser before accessing example.com.</body></html>'
      error = described_class.no_scraper_found_for(Nokogiri::HTML('<html><body></body></html>'), body: interstitial)

      expect(error.surface_category).to eq(:blocked_surface)
    end
  end

  describe '.no_scraper_found' do
    it 'raises a clear error for unknown categories' do
      valid = Html2rss::AutoSource::SurfaceCategory::MESSAGES.keys.join(', ')

      expect { described_class.no_scraper_found(:bogus) }
        .to raise_error(Html2rss::AutoSource::ScraperContractError,
                        "Unknown category: :bogus. Valid categories are: #{valid}")
    end

    it 'names the category in the message and as surface_category', :aggregate_failures do
      error = described_class.no_scraper_found(:app_shell)

      expect(error.message).to eq("No scrapers found: #{Html2rss::AutoSource::SurfaceCategory::MESSAGES.fetch(:app_shell)}")
      expect(error).to have_attributes(surface_category: :app_shell, attempts: [], kind: :empty)
    end
  end
end

# rubocop:enable RSpec/ExampleLength
