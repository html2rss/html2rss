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

      context 'with link lists that carry no article traits' do
        def story(slug, path: 'news')
          %(<article><h2><a href="/#{path}/#{slug}">Story #{slug} out now</a></h2>) +
            %(<time datetime="2024-03-12">12 March 2024</time><p>Summary of story #{slug} for the day.</p></article>)
        end

        def link(path, slug) = %(<li><a href="/#{path}/#{slug}">Zone #{slug} hub page</a></li>)

        def links(path, *slugs) = slugs.map { link(path, _1) }.join

        def urls(html)
          klass.new(Nokogiri::HTML5("<html><body><main>#{html}</main></body></html>"),
                    url: 'https://example.com/').map { _1.url.to_s }.sort
        end

        let(:klass) { scraper_class }
        let(:listing) { (1..8).map { story("lead-#{_1}") }.join }

        it 'drops bare links into a part of the site no story of the page lives in' do
          topics = links('zone', 'alpha', 'beta', 'gamma')

          expect(urls("#{listing}<ul>#{topics}</ul>").grep(/zone/)).to be_empty
        end

        it 'keeps the stories of the listing' do
          topics = links('zone', 'alpha', 'beta')

          expect(urls("#{listing}<ul>#{topics}</ul>").grep(/lead-/).size).to eq(8)
        end

        it 'keeps bare links into the part of the site the stories live in' do
          picks = links('news', 'pick-a', 'pick-b', 'pick-c')

          expect(urls("#{listing}<ul>#{picks}</ul>").grep(/pick-/).size).to eq(3)
        end

        it 'keeps bare links whose path reads as an article' do
          dated = links('2024/03', 'dated-a', 'dated-b', 'dated-c')

          expect(urls("#{listing}<ul>#{dated}</ul>").grep(/dated-/).size).to eq(3)
        end

        it 'keeps bare links whose path ends in an article id' do
          ids = links('zone', '1234567', '2345678')

          expect(urls("#{listing}<ul>#{ids}</ul>").grep(/zone/).size).to eq(2)
        end

        it 'keeps bare links that carry a summary' do
          summarized = (1..2).map do |n|
            %(<li><a href="/zone/s#{n}">Zone s#{n} hub page</a><p>A summary of zone s#{n} for the reader.</p></li>)
          end.join

          expect(urls("#{listing}<ul>#{summarized}</ul>").grep(/zone/).size).to eq(2)
        end

        it 'keeps them when they are most of the cards' do
          topics = (1..6).map { link('zone', "hub-#{_1}") }.join

          expect(urls("#{story('lead-a')}#{story('lead-b')}<ul>#{topics}</ul>").grep(/zone/).size).to eq(6)
        end

        it 'keeps a short list of them when nothing else is on the page' do
          topics = links('zone', 'alpha', 'beta', 'gamma')

          expect(urls("<ul>#{topics}</ul>").size).to eq(3)
        end

        it 'keeps an undated list of articles' do
          plain = (1..5).map { link('news', "plain-story-#{_1}") }.join

          expect(urls("<ul>#{plain}</ul>").size).to eq(5)
        end

        it 'drops bare links in a nav even when they are most of the cards' do
          tabs = links('project', 'issues', 'pulls', 'security')

          expect(urls("#{story('lead-a')}<nav><ul>#{tabs}</ul></nav>").grep(/project/)).to be_empty
        end

        it 'keeps bare links with a headline into another part of the site' do
          columns = (1..2).map do |n|
            %(<li><a href="/zone/c#{n}">Zone c#{n}: a long headline that reads like a story of its own</a></li>)
          end.join

          expect(urls("#{listing}<ul>#{columns}</ul>").grep(/zone/).size).to eq(2)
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
