# frozen_string_literal: true

RSpec.describe Html2rss::AutoSource::Scraper::PageCards do
  [Html2rss::AutoSource::Scraper::Html, Html2rss::AutoSource::Scraper::SemanticHtml].each do |scraper_class|
    describe scraper_class.name do
      let(:slugs) { %w[launch-update api-rollout summer-release] }
      let(:parsed_body) do
        cards = slugs.map do |slug|
          %(<article><h2><a href="/news/#{slug}">Story #{slug} out</a></h2><p>12 March 2024</p></article>)
        end
        Nokogiri::HTML5("<html><body><main>#{cards.join}</main></body></html>")
      end

      it 'probes detection against the fixed detection URL', :aggregate_failures do
        allow(scraper_class).to receive(:new).and_call_original

        expect(scraper_class.articles?(parsed_body)).to be(true)
        expect(scraper_class).to have_received(:new).with(parsed_body, url: described_class::DETECTION_BASE_URL)
        expect(scraper_class.articles?(nil)).to be(false)
      end

      it 'builds its own link resolver and document from the page url when none are provided', :aggregate_failures do
        allow(Html2rss::AutoSource::Scoring::LinkResolver).to receive(:new).and_call_original
        allow(Html2rss::Html::SST::Normalizer).to receive(:call).and_call_original

        expect(scraper_class.new(parsed_body, url: 'https://example.org/')).to be_extractable
        expect(Html2rss::AutoSource::Scoring::LinkResolver).to have_received(:new).with('https://example.org/')
        expect(Html2rss::Html::SST::Normalizer).to have_received(:call).with(parsed_body, vocabulary: anything)
      end

      it 'reads a naive leftover date in the given time zone' do # rubocop:disable RSpec/ExampleLength
        cards = slugs.map do |slug|
          %(<article><h2><a href="/news/#{slug}">Story #{slug} out now</a></h2><p>12 March 2024</p></article>)
        end
        dated = Nokogiri::HTML5("<html><body><main>#{cards.join}</main></body></html>")
        scraper = scraper_class.new(dated, url: 'https://example.org/', time_zone: 'Europe/Berlin')

        expect(scraper.to_a.first.published_at.zone).to eq('+01:00')
      end

      context 'with cards inside a navigation landmark' do
        def card(slug)
          %(<article><h2><a href="/news/#{slug}">Story #{slug} out now</a></h2>) +
            %(<time datetime="2024-03-12">12 March 2024</time><p>Summary of story #{slug} for the day.</p></article>)
        end

        def weak_card(slug) = %(<article><h2><a href="/news/#{slug}">Story #{slug} out now</a></h2></article>)

        def urls(html)
          klass.new(Nokogiri::HTML5("<html><body><main>#{html}</main></body></html>"),
                    url: 'https://example.com/').map { _1.url.to_s }.sort
        end

        let(:klass) { scraper_class }
        let(:listing) { slugs.map { card(_1) }.join }
        let(:expected_urls) { slugs.map { "https://example.com/news/#{_1}" }.sort }

        %i[nav menu].each do |tag| # rubocop:disable Performance/CollectionLiteralInLoop
          it "drops an undated minority in a #{tag} beside the listing" do
            expect(urls("#{listing}<#{tag}>#{weak_card('tab-a')}#{weak_card('tab-b')}</#{tag}>")).to eq(expected_urls)
          end

          it "drops undated cards that are exactly half in a #{tag}" do
            main = (1..4).map { card("lead-#{_1}") }.join
            tabs = (1..4).map { weak_card("tab-#{_1}") }.join

            expect(urls("#{main}<#{tag}>#{tabs}</#{tag}>").grep(/tab-/)).to be_empty
          end

          it "keeps a dated minority in a #{tag} beside the listing" do
            main = (1..8).map { card("lead-#{_1}") }.join
            dated = (1..5).map { card("dated-#{_1}") }.join

            expect(urls("#{main}<#{tag}>#{dated}</#{tag}>").grep(/dated-/).size).to eq(5)
          end
        end

        it 'keeps a dated list in a nav beside a few cards' do
          archive = (1..20).map { card("archive-#{_1}") }.join

          expect(urls("#{card('lead-a')}#{card('lead-b')}<nav aria-label=\"Archive\">#{archive}</nav>").size).to eq(22)
        end

        it 'keeps a titles-only list that is the majority of the cards' do
          tabs = (1..5).map { weak_card("tab-#{_1}") }.join

          expect(urls("#{card('lead-a')}#{card('lead-b')}<nav>#{tabs}</nav>")).to include('https://example.com/news/tab-3')
        end

        it 'keeps the cards of an aside beside the listing' do
          expect(urls("#{listing}<aside>#{weak_card('side-pick')}</aside>")).to include('https://example.com/news/side-pick')
        end
      end

      context 'with bare links in a navigation landmark' do
        def story(slug)
          %(<article><h2><a href="/news/#{slug}">Story #{slug} out now</a></h2>) +
            %(<time datetime="2024-03-12">12 March 2024</time><p>Summary of story #{slug} for the day.</p></article>)
        end

        def links(path, *slugs) = slugs.map { %(<li><a href="/#{path}/#{_1}">Zone #{_1} hub page</a></li>) }.join

        def urls(html)
          klass.new(Nokogiri::HTML5("<html><body><main>#{html}</main></body></html>"),
                    url: 'https://example.com/').map { _1.url.to_s }.sort
        end

        let(:klass) { scraper_class }
        let(:tabs) { links('zone', 'alpha', 'beta', 'gamma', 'delta', 'epsilon', 'zeta') }

        it 'drops them although they are most of the cards' do
          expect(urls("#{story('lead-a')}#{story('lead-b')}<nav><ul>#{tabs}</ul></nav>")).to eq(
            %w[https://example.com/news/lead-a https://example.com/news/lead-b]
          )
        end

        it 'keeps them when no other card would remain' do
          expect(urls("<nav><ul>#{tabs}</ul></nav>").size).to eq(6)
        end

        it 'keeps them when a single story would remain' do
          expect(urls("#{story('lead-a')}<nav><ul>#{tabs}</ul></nav>").size).to be > 1
        end

        it 'keeps bare links outside a navigation landmark' do
          expect(urls("#{story('lead-a')}#{story('lead-b')}<ul>#{tabs}</ul>").grep(/zone/).size).to eq(6)
        end

        it 'keeps bare links whose path reads as an article' do
          posts = links('news', 'plain-story-one', 'plain-story-two', 'plain-story-three')

          kept = urls("#{story('lead-a')}#{story('lead-b')}<nav><ul>#{posts}</ul></nav>")

          expect(kept.grep(/plain-story/).size).to eq(3)
        end
      end

      it 'can be built for a url alone' do
        expect { scraper_class.new(url: 'https://example.org/') }.not_to raise_error
      end

      it 'reuses a provided document and link resolver', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        resolver = Html2rss::AutoSource::Scoring::LinkResolver.new('https://example.org/')
        document = Html2rss::Html::SST::Normalizer.call(parsed_body, vocabulary: resolver.vocabulary)
        allow(Html2rss::Html::SST::Normalizer).to receive(:call)
        allow(Html2rss::AutoSource::Scoring::LinkResolver).to receive(:new)

        scraper = scraper_class.new(nil, url: 'https://example.org/', document:, link_resolver: resolver)

        expect(scraper).to be_extractable
        expect(Html2rss::Html::SST::Normalizer).not_to have_received(:call)
        expect(Html2rss::AutoSource::Scoring::LinkResolver).not_to have_received(:new)
      end
    end
  end
end
