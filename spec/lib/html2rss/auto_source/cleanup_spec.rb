# frozen_string_literal: true

# rubocop:disable RSpec/MultipleMemoizedHelpers

RSpec.describe Html2rss::AutoSource::Cleanup do
  def semantic = Html2rss::AutoSource::Scraper::SemanticHtml

  let(:url) { Html2rss::Url.from_absolute('http://example.com') }
  let(:vocabulary) { Html2rss::Vocabulary[nil] }
  let(:articles) do
    [
      instance_double(Html2rss::Article, scraper: semantic,
                                         valid?: true,
                                         url: Html2rss::Url.from_relative('http://example.com/article0', 'http://example.com'),
                                         title: 'Valid Article One'),
      instance_double(Html2rss::Article, scraper: semantic,
                                         valid?: true,
                                         url: Html2rss::Url.from_relative('http://example.com/article1', 'http://example.com'),
                                         title: 'Valid Article Two'),
      instance_double(Html2rss::Article, scraper: semantic,
                                         valid?: false,
                                         url: Html2rss::Url.from_relative('http://example.com/article2', 'http://example.com'),
                                         title: 'Invalid Article'),
      instance_double(Html2rss::Article, scraper: semantic,
                                         valid?: true,
                                         url: Html2rss::Url.from_relative('http://other.example/article3', 'http://example.com'),
                                         title: 'Different Domain Article'),
      instance_double(Html2rss::Article, scraper: semantic,
                                         valid?: true,
                                         url: Html2rss::Url.from_relative('ftp://example.com/article4', 'http://example.com'),
                                         title: 'Non-HTTP Article'),
      instance_double(Html2rss::Article, scraper: semantic,
                                         valid?: true,
                                         url: Html2rss::Url.from_relative('http://example.com/article5', 'http://example.com'),
                                         title: 'Short')
    ]
  end

  describe '::DEFAULT_CONFIG' do
    it 'denies off-domain article URLs by default' do
      expect(described_class::DEFAULT_CONFIG.fetch(:keep_different_domain)).to be(false)
    end

    it 'drops sponsored items by default' do
      expect(described_class::DEFAULT_CONFIG.fetch(:keep_sponsored)).to be(false)
    end
  end

  describe '.admission_hint' do
    it 'explains the keep_different_domain trust tradeoff when that drop emptied admission',
       :aggregate_failures do
      hint = described_class.admission_hint('different_domain' => 2)

      expect(hint).to eq(described_class::DIFFERENT_DOMAIN_HINT)
      expect(hint).to include('keep_different_domain')
      expect(hint).to include('any domain supplied by the source')
    end

    it 'names keep_sponsored when sponsored drops emptied admission' do
      expect(described_class.admission_hint('sponsored' => 1)).to eq(described_class::SPONSORED_HINT)
    end

    it 'names both flags when both reasons dropped items' do
      expect(described_class.admission_hint('sponsored' => 1, 'different_domain' => 1))
        .to include('--keep-different-domain').and include('--keep-sponsored')
    end

    it 'returns nil when different_domain was not the emptying reason' do
      expect(described_class.admission_hint('short_title' => 1)).to be_nil
    end
  end

  describe '.call' do
    subject(:result) { described_class.call(articles, vocabulary:, url:, keep_different_domain:) }

    let(:cleaned) { result.articles }
    let(:keep_different_domain) { false }
    let!(:fixed_facts) { Html2rss::AutoSource::LinkDestination::DestinationFacts.build(url, vocabulary:) }

    # rubocop:disable-next RSpec/ExampleLength -- articles + multi-reason tallies
    it 'removes invalid articles and tallies the drop', :aggregate_failures do
      expect(cleaned).not_to include(articles[2])
      expect(result.drop_tallies).to include(
        'invalid' => 1,
        'low_word_count' => 1,
        'different_domain' => 1,
        'bad_scheme' => 1
      )
      expect(result.drop_tallies).to be_frozen
    end

    it 'reads route facts through the injected lookup, never building them itself', :aggregate_failures do
      seen = []
      allow(Html2rss::AutoSource::LinkDestination::DestinationFacts).to receive(:build)
      described_class.call(articles, vocabulary:, url:, facts: ->(arg) { fixed_facts.tap { seen << arg } })

      expect(seen).not_to be_empty
      expect(Html2rss::AutoSource::LinkDestination::DestinationFacts).not_to have_received(:build)
    end

    it 'judges titles with the injected classifier', :aggregate_failures do
      classifier = instance_spy(Html2rss::AutoSource::LinkDestination::TextClassifier, read_more?: false)

      described_class.call(articles, vocabulary:, url:, classifier:)

      expect(classifier).to have_received(:read_more?).with('Valid Article One').at_least(:once)
    end

    it 'logs article counts before and after cleanup', :aggregate_failures do
      allow(Html2rss::Log).to receive(:debug)
      start_count = articles.size
      described_class.call(articles, vocabulary:, url:)

      expect(Html2rss::Log).to have_received(:debug).with("Cleanup: start with #{start_count} articles")
      expect(Html2rss::Log).to have_received(:debug).with("Cleanup: end with #{articles.size} articles")
    end

    context 'with duplicated articles' do
      let(:duplicated_url_article) do
        instance_double(Html2rss::Article, scraper: semantic,
                                           valid?: true,
                                           url: articles.first.url,
                                           title: 'Duplicated Article Title')
      end

      before do
        allow(articles.first).to receive(:merge).and_return(articles.first)
        articles << duplicated_url_article
      end

      it 'folds the later copy into the first one', :aggregate_failures do
        expect(cleaned).not_to include(duplicated_url_article)
        expect(cleaned.first).to be(articles.first)
        expect(articles.first).to have_received(:merge).with(duplicated_url_article)
        expect(result.drop_tallies['duplicate_url']).to eq(1)
      end
    end

    # rubocop:disable-next RSpec/MultipleMemoizedHelpers -- a feed item and its page card
    context 'with a native feed item and a page card of the same article' do
      let(:feed_item) do
        Html2rss::Article.new(id: 'feed-1', title: 'Publisher headline of the story', url: 'https://example.com/story',
                              guid: 'feed-guid-1', published_at: '2026-11-02T08:00:00Z', description: 'Feed summary.',
                              scraper: Html2rss::AutoSource::Scraper::NativeFeed)
      end
      let(:page_card) do
        Html2rss::Article.new(id: 'card-1', title: 'Kicker: Card headline of the story',
                              url: 'https://example.com/story/', image: 'https://example.com/img/story.jpg',
                              categories: ['City'], description: 'Card teaser.', published_at: '2026-11-10',
                              scraper: Html2rss::AutoSource::Scraper::SemanticHtml)
      end
      let(:articles) { [feed_item, page_card] }

      it 'keeps one item with the feed fields and the page image and categories', :aggregate_failures do
        kept = { title: feed_item.title, guid: feed_item.guid, description: 'Feed summary.', url: feed_item.url,
                 published_at: feed_item.published_at, scraper: feed_item.scraper }
        expect(result.articles).to contain_exactly(have_attributes(**kept, image: page_card.image,
                                                                           categories: ['City']))
        expect(result.drop_tallies).to eq('duplicate_url' => 1)
      end
    end

    context 'with a native feed item and a page card of the same title under another URL' do
      def build(title, path, scraper, **fields)
        Html2rss::Article.new(id: path, title:, url: "https://example.com#{path}", scraper:, **fields)
      end

      def sponsor_links
        links = instance_double(Html2rss::AutoSource::PageLinks)
        allow(links).to receive(:sponsored?) { _1.path == '/news/1.12' }
        allow(links).to receive(:identity, &:article_identity)
        allow(links).to receive(:without_placement, &:itself)
        links
      end

      def with_sponsored_card(keep_sponsored:)
        links = sponsor_links
        card = build('Publisher headline of the story', '/news/1.12', semantic)
        described_class.call([feed_item, card], vocabulary:, url:, keep_sponsored:, page_links: -> { links })
      end

      let(:feed) { Html2rss::AutoSource::Scraper::NativeFeed }
      let(:feed_item) do
        build('Publisher headline of the story', '/news/publisher-headline-of-the-story-1.1', feed,
              guid: 'feed-guid-1', published_at: '2026-11-02T08:00:00Z')
      end

      it 'keeps the feed item, filled with the card fields it lacks', :aggregate_failures do
        card = build('Publisher headline of the story', '/news/1.1', semantic, image: 'https://example.com/a.jpg')
        result = described_class.call([feed_item, card], vocabulary:, url:)

        kept = { url: feed_item.url, guid: feed_item.guid, scraper: feed }
        expect(result.articles).to contain_exactly(have_attributes(**kept, image: card.image))
        expect(result.drop_tallies).to eq('duplicate_title' => 1)
      end

      it 'folds a card that comes before the feed item', :aggregate_failures do
        card = build('Publisher headline of the story', '/news/1.1', semantic)
        result = described_class.call([card, feed_item], vocabulary:, url:)

        expect(result.articles).to contain_exactly(have_attributes(url: feed_item.url, scraper: feed))
      end

      it 'folds a card dated within a day of the feed item and keeps one dated further apart', :aggregate_failures do
        near = build('Publisher headline of the story', '/news/1.8', semantic, published_at: '2026-11-02T20:00:00Z')
        far = build('Publisher headline of the story', '/news/1.9', semantic, published_at: '2026-11-09T08:00:00Z')
        result = described_class.call([feed_item, near, far], vocabulary:, url:)

        expect(result.articles.map { _1.url.path }).to eq(%w[/news/publisher-headline-of-the-story-1.1 /news/1.9])
      end

      it 'folds a date-only card into a timestamped feed item of the same day' do
        card = build('Publisher headline of the story', '/news/1.13', semantic, published_at: '2026-11-02')

        expect(described_class.call([feed_item, card], vocabulary:, url:).articles.size).to eq(1)
      end

      it 'never folds a title under the word floor, so a generic label keeps its stories apart' do
        feed_short = build('Live updates', '/news/live-updates-1.10', feed)
        card = build('Live updates', '/news/1.11', semantic)

        tallies = described_class.call([feed_short, card], vocabulary:, url:).drop_tallies

        expect(tallies).not_to include('duplicate_title')
      end

      it 'keeps a card the page marks as sponsored apart when sponsored items are kept' do
        result = with_sponsored_card(keep_sponsored: true)

        expect(result.articles.size).to eq(2)
      end

      it 'drops a sponsored card as sponsored, not as a duplicate title, by default', :aggregate_failures do
        result = with_sponsored_card(keep_sponsored: false)

        expect(result.articles.size).to eq(1)
        expect(result.drop_tallies).to include('sponsored' => 1)
      end

      it 'keeps a card of another title or another host', :aggregate_failures do
        other_title = build('Another headline of the story', '/news/1.2', semantic)
        other_host = Html2rss::Article.new(id: 'x', title: feed_item.title, url: 'https://sub.example.com/news/1.3',
                                           scraper: semantic)
        result = described_class.call([feed_item, other_title, other_host], vocabulary:, url:)

        expect(result.articles.size).to eq(3)
      end

      it 'keeps two page cards of one title when no feed item carries it' do
        cards = [build('Council vote live updates', '/news/1.4', semantic),
                 build('Council vote live updates', '/news/1.5', semantic)]

        expect(described_class.call([feed_item, *cards], vocabulary:, url:).articles.size).to eq(3)
      end

      it 'leaves feed-only duplicates and structured-tier items alone', :aggregate_failures do
        twin = build(feed_item.title, '/news/other-slug-1.6', feed)
        json = build(feed_item.title, '/news/1.7', Html2rss::AutoSource::Scraper::JsonState)
        result = described_class.call([feed_item, twin, json], vocabulary:, url:, corroboration: nil)

        expect(result.articles.size).to eq(3)
      end
    end

    context 'with a native feed episode and a page card carrying another file' do
      let(:feed_item) do
        Html2rss::Article.new(id: 'feed-1', title: 'Episode one of the show', url: 'https://example.com/story',
                              enclosures: [{ url: Html2rss::Url.from_absolute('https://example.com/feed/1.mp3'),
                                             type: 'audio/mpeg', bytes_length: 12_345, duration: 2700 }],
                              scraper: Html2rss::AutoSource::Scraper::NativeFeed)
      end
      let(:articles) do
        [feed_item,
         Html2rss::Article.new(id: 'card-1', title: 'Episode one of the show', url: 'https://example.com/story/',
                               enclosures: [{ url: Html2rss::Url.from_absolute('https://example.com/page/1.mp3') }],
                               scraper: Html2rss::AutoSource::Scraper::SemanticHtml)]
      end

      it 'keeps the feed enclosure' do
        feed_file = have_attributes(url: Html2rss::Url.from_absolute('https://example.com/feed/1.mp3'),
                                    duration: 2700)
        expect(result.articles).to contain_exactly(have_attributes(enclosures: contain_exactly(feed_file)))
      end
    end

    context 'with a read-more copy of an article that also has a real title' do
      let(:read_more_first) do
        instance_double(Html2rss::Article, scraper: semantic, valid?: true, url: articles.first.url,
                                           title: 'More about «Valid Article One»')
      end

      before do
        articles.unshift(read_more_first)
        allow(articles[1]).to receive(:merge).and_return(articles[1])
      end

      it 'keeps the real title whichever copy comes first', :aggregate_failures do
        expect(cleaned.map(&:title)).to include('Valid Article One')
        expect(cleaned).not_to include(read_more_first)
        expect(result.drop_tallies['duplicate_url']).to eq(1)
      end
    end

    context 'with a Chinese read-more copy of an article that also has a real title' do
      let(:read_more_first) do
        instance_double(Html2rss::Article, scraper: semantic, valid?: true,
                                           url: articles.first.url, title: '阅读全文')
      end

      before do
        articles.unshift(read_more_first)
        allow(articles[1]).to receive(:merge).and_return(articles[1])
      end

      it 'folds the copy into the titled one, and reads the label as junk, on a Chinese page only',
         :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        zh = Html2rss::Vocabulary[:zh]
        result = described_class.call(articles.dup, vocabulary: zh, url:)

        expect(result.articles).not_to include(read_more_first)
        expect(articles[1]).to have_received(:merge).with(read_more_first)
        expect(result.drop_tallies['duplicate_url']).to eq(1)
        expect([zh, vocabulary].map { described_class.junk_reason('阅读全文', vocabulary: _1) }).to eq([:cta, nil])
      end

      it 'leaves several read-more copies of one article out of the merge', :aggregate_failures do
        other = instance_double(Html2rss::Article, scraper: semantic, valid?: true,
                                                   url: articles.first.url, title: '阅读全文')
        tallies = described_class.call([other, *articles], vocabulary: Html2rss::Vocabulary[:zh], url:).drop_tallies

        expect(articles[1]).not_to have_received(:merge)
        expect(tallies['duplicate_url']).to eq(2)
      end
    end

    context 'with real articles: a read-more card copy and its titled copy' do
      let(:titled) do
        Html2rss::Article.new(id: 'headline', title: 'Real headline of the story', url: 'https://example.com/story',
                              image: 'https://example.com/headline.jpg')
      end
      let(:read_more) do
        Html2rss::Article.new(id: 'card', title: 'Continue reading', url: 'https://example.com/story/',
                              description: 'The card summary.', image: 'https://example.com/card.jpg')
      end
      let(:expected) do
        have_attributes(title: 'Real headline of the story', description: 'The card summary.',
                        image: Html2rss::Url.from_absolute('https://example.com/headline.jpg'))
      end

      it 'puts the summary on the titled copy and lets its fields win', :aggregate_failures do
        result = described_class.call([titled, read_more], vocabulary:, url:)

        expect(result.articles).to contain_exactly(expected)
        expect(result.drop_tallies['duplicate_url']).to eq(1)
      end

      it 'does the same when the read-more copy comes first', :aggregate_failures do
        result = described_class.call([read_more, titled], vocabulary:, url:)

        expect(result.articles).to contain_exactly(expected)
        expect(result.drop_tallies['duplicate_url']).to eq(1)
      end
    end

    # rubocop:disable-next RSpec/MultipleMemoizedHelpers -- verdict stub + two scraper cohorts
    context 'with a corroboration page check' do
      subject(:result) { described_class.call(articles, vocabulary:, url:, corroboration:) }

      let(:corroboration) { instance_double(Html2rss::AutoSource::Corroboration) }
      let(:structured) { Html2rss::AutoSource::Scraper::JsonState }
      let(:heuristic) { Html2rss::AutoSource::Scraper::SemanticHtml }
      let(:verdicts) do
        { '/menu' => :chrome_only, '/hidden' => :not_on_page, '/thin' => :unlikely, '/story-one' => :chrome_only }
      end
      let(:articles) do
        [
          ['/story-one', structured], ['/menu', structured], ['/hidden', structured], ['/thin', structured],
          ['/story-two', structured], ['/story-one', heuristic], ['/broken', structured]
        ].map do |path, scraper|
          instance_double(Html2rss::Article, valid?: path != '/broken', scraper:, title: "Story title for #{path}",
                                             url: Html2rss::Url.from_absolute("http://example.com#{path}"))
        end
      end

      before do
        allow(corroboration).to receive(:verdict) do |article, **|
          article.scraper == structured ? verdicts.fetch(article.url.path, :keep) : :keep
        end
        allow(corroboration).to receive(:canonical_url).and_return(nil)
      end

      it 'tallies each drop verdict under its own reason', :aggregate_failures do
        expect(result.drop_tallies).to eq('invalid' => 1, 'chrome_only' => 2, 'not_on_page' => 1, 'unlikely' => 1)
        expect(result.articles.map { [_1.url.path, _1.scraper] })
          .to eq([['/story-two', structured], ['/story-one', heuristic]])
      end

      it 'checks valid items only, each with its scraper cohort', :aggregate_failures do
        given = articles.dup
        result

        expect(corroboration).to have_received(:verdict).exactly(6).times
        expect(corroboration).to have_received(:verdict).with(given[1], cohort: given.first(5))
        expect(corroboration).to have_received(:verdict).with(given[5], cohort: [given[5]])
      end
    end

    # rubocop:disable-next RSpec/MultipleMemoizedHelpers -- page links stub + scraper articles
    context 'with sponsored items on the page' do
      subject(:result) do
        described_class.call(articles, vocabulary:, url:, keep_sponsored:, page_links: lambda {
          page_links
        })
      end

      let(:keep_sponsored) { false }
      let(:page_links) { instance_double(Html2rss::AutoSource::PageLinks) }
      let(:sponsored_paths) { %w[/paid-one /paid-two /paid-feed] }
      let(:articles) do
        [
          ['/story-one', Html2rss::AutoSource::Scraper::SemanticHtml], ['/paid-one', Html2rss::AutoSource::Scraper::Html],
          ['/paid-two', Html2rss::AutoSource::Scraper::Schema], ['/paid-feed', Html2rss::AutoSource::Scraper::NativeFeed]
        ].map do |path, scraper|
          instance_double(Html2rss::Article, valid?: true, scraper:, title: "Story title for #{path}",
                                             url: Html2rss::Url.from_absolute("http://example.com#{path}"))
        end
      end

      before do
        allow(page_links).to receive(:sponsored?) { sponsored_paths.include?(_1.path) }
        allow(page_links).to receive(:identity, &:article_identity)
        allow(page_links).to receive(:without_placement, &:itself)
      end

      it 'drops sponsored items of every source, the native feed included, under the sponsored tally',
         :aggregate_failures do
        expect(result.articles.map { _1.url.path }).to eq(%w[/story-one])
        expect(result.drop_tallies).to eq('sponsored' => 3)
      end

      it 'admits sponsored items unchanged when keep_sponsored is on, without reading the page',
         :aggregate_failures do
        kept = described_class.call(articles, vocabulary:, url:, keep_sponsored: true, page_links: -> { page_links })

        expect(kept.articles.map { _1.url.path }).to eq(%w[/story-one /paid-one /paid-two /paid-feed])
        expect(kept.drop_tallies).to be_empty
        expect(page_links).not_to have_received(:sponsored?)
      end

      it 'drops sponsored items when keep_sponsored is omitted' do
        omitted = described_class.call(articles, vocabulary:, url:, page_links: -> { page_links })
        expect(omitted.drop_tallies).to eq('sponsored' => 3)
      end

      it 'admits every item without page links' do
        expect(described_class.call(articles, vocabulary:, url:).articles.size).to eq(4)
      end
    end

    # rubocop:disable-next RSpec/MultipleMemoizedHelpers -- corroboration stub + two scraper articles
    context 'when a corroborated item differs from its rendered anchor by scheme or tracking params' do
      subject(:result) { described_class.call(articles, vocabulary:, url:, corroboration:) }

      let(:corroboration) { instance_double(Html2rss::AutoSource::Corroboration, verdict: :keep) }
      let(:structured) { Html2rss::AutoSource::Scraper::JsonState }
      let(:heuristic) { Html2rss::AutoSource::Scraper::SemanticHtml }
      let(:articles) do
        [
          Html2rss::Article.new(id: 's', title: 'Story title for structured', scraper: structured,
                                url: 'http://example.com/story?utm_source=feed'),
          Html2rss::Article.new(id: 'h', title: 'Story title for heuristic', scraper: heuristic,
                                url: 'https://example.com/story')
        ]
      end

      before do
        allow(corroboration).to receive(:canonical_url) do |article|
          Html2rss::Url.from_absolute('https://example.com/story') if article.scraper == structured
        end
      end

      it 'takes the anchor URL, then merges the duplicate', :aggregate_failures do
        expect(result.articles.map { [_1.url.to_s, _1.scraper] })
          .to eq([['https://example.com/story', structured]])
        expect(result.drop_tallies).to eq('duplicate_url' => 1)
      end
    end

    context 'when a structured item whose id is its raw URL is rewritten to the anchor URL' do
      subject(:result) { described_class.call(articles, vocabulary:, url:, corroboration:) }

      let(:corroboration) { instance_double(Html2rss::AutoSource::Corroboration, verdict: :keep) }
      let(:structured) { Html2rss::AutoSource::Scraper::JsonDocument }
      let(:raw) { 'http://example.com/story?utm_source=feed' }
      let(:articles) do
        [Html2rss::Article.new(id: raw, title: 'Story title for structured', scraper: structured, url: raw)]
      end

      before do
        allow(corroboration).to receive(:canonical_url)
          .and_return(Html2rss::Url.from_absolute('https://example.com/story'))
      end

      it 'keeps the id, so the guid changes only with the URL as before', :aggregate_failures do
        item = result.articles.first

        expect(item.url.to_s).to eq('https://example.com/story')
        expect(item.id).to eq(raw)
        expect(item.guid).to eq(Html2rss::Article.new(id: raw, url: 'https://example.com/story').guid)
      end
    end

    # rubocop:disable-next RSpec/MultipleMemoizedHelpers -- real page links + article factory
    context 'when the page links live-blog entries' do
      subject(:result) { described_class.call(articles, vocabulary:, url:, page_links: -> { page_links }) }

      let(:url) { Html2rss::Url.from_absolute('https://example.com/news/') }
      let(:resolver) { Html2rss::AutoSource::Scoring::LinkResolver.new('https://example.com/news/') }
      let(:page_links) do
        cards = hrefs.map { |href| %(<article><a href="#{href}">Story</a></article>) }
        html = "<html><body><main>#{cards.join}</main></body></html>"
        Html2rss::AutoSource::PageLinks.build(document_for(html), link_resolver: resolver)
      end
      let(:articles) do
        hrefs.map { |href| Html2rss::Article.new(id: href, title: 'A Reasonably Long Story Title', url: "https://example.com#{href}") }
      end

      let(:hrefs) { %w[/news/live?focusId=1 /news/live?focusId=2] }

      it 'keeps one item whose url is the bare live blog', :aggregate_failures do
        expect(result.articles.map { _1.url.to_s }).to eq(%w[https://example.com/news/live])
        expect(result.drop_tallies).to eq('duplicate_url' => 1)
      end

      it 'gives the same url with one entry link, so the guid stays stable' do
        hrefs.replace(%w[/news/live?focusId=1])
        expect(result.articles.map { _1.url.to_s }).to eq(%w[https://example.com/news/live])
      end
    end

    # rubocop:disable-next RSpec/MultipleMemoizedHelpers -- real page links + article factory
    context 'when the page places stories with a placement param' do
      subject(:result) { described_class.call(articles, vocabulary:, url:, page_links: -> { page_links }) }

      let(:url) { Html2rss::Url.from_absolute('https://example.com/news/') }
      let(:resolver) { Html2rss::AutoSource::Scoring::LinkResolver.new('https://example.com/news/') }
      let(:hrefs) do
        stories = %w[a b c]
        stories.map { "/news/#{_1}?pos=top" } + stories.map { "/news/#{_1}?pos=latest" } +
          %w[/news/read.php?id=1 /news/read.php?id=2]
      end
      let(:page_links) do
        cards = hrefs.map { |href| %(<article><a href="#{href}">Story</a></article>) }
        html = "<html><body><main>#{cards.join}</main></body></html>"
        Html2rss::AutoSource::PageLinks.build(document_for(html), link_resolver: resolver)
      end
      let(:article_at) do
        lambda do |path, title = 'A Reasonably Long Story Title'|
          Html2rss::Article.new(id: path, title:, url: "https://example.com#{path}")
        end
      end
      let(:articles) do
        [article_at['/news/a?pos=top'], article_at['/news/b?pos=latest'], article_at['/news/a?pos=latest'],
         article_at['/news/read.php?id=1'], article_at['/news/read.php?id=2']]
      end

      it 'merges the copies into one item with the placement param dropped, id params kept', :aggregate_failures do
        expect(result.articles.map { _1.url.to_s })
          .to eq(%w[https://example.com/news/a https://example.com/news/b https://example.com/news/read.php?id=1
                    https://example.com/news/read.php?id=2])
        expect(result.drop_tallies).to eq('duplicate_url' => 1)
      end

      it 'drops a read-more copy of a story linked under another value', :aggregate_failures do
        read_more = article_at['/news/b?pos=top', 'Read more']

        expect(described_class.call([*articles, read_more], vocabulary:, url:, page_links: lambda {
          page_links
        }).drop_tallies)
          .to eq('duplicate_url' => 2)
      end

      it 'rejects the page itself under any placement value', :aggregate_failures do
        page = [article_at['/news/?pos=top'], *articles]
        self_link = described_class.call(page, vocabulary:, url:, page_links: -> { page_links })

        expect(self_link.drop_tallies).to eq('duplicate_url' => 1, 'self_link' => 1)
      end

      it 'keeps every param significant without page links' do
        expect(described_class.call(articles, vocabulary:, url:).articles.size).to eq(5)
      end
    end

    context 'when URLs differ only by fragment' do
      let(:url) { Html2rss::Url.from_absolute('http://example.com/news') }
      let(:articles) do
        [
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('http://example.com/story-one'),
                                             title: 'First Story Title Here'),
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('http://example.com/story-one#comments'),
                                             title: 'Same Story Different Fragment'),
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('http://example.com/news#section'),
                                             title: 'Self Link With Fragment Text'),
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('http://example.com/news'),
                                             title: 'Exact Self Link Title Words')
        ]
      end

      before { articles.values_at(0, 2).each { |first| allow(first).to receive(:merge).and_return(first) } }

      it 'dedupes fragment variants and rejects page self-links', :aggregate_failures do
        expect(cleaned.map { |article| article.url.to_s }).to eq(['http://example.com/story-one'])
        expect(cleaned.size).to eq(1)
        expect(result.drop_tallies).to include('duplicate_url' => 2, 'self_link' => 1)
      end
    end

    context 'when an item URL is a scheme, tracking, or trailing-slash variant of the page URL' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com/news') }
      let(:article_at) do
        lambda do |href|
          instance_double(Html2rss::Article, scraper: semantic, valid?: true, url: Html2rss::Url.from_absolute(href),
                                             title: 'A Reasonably Long Story Title')
        end
      end

      %w[http://example.com/news https://example.com/news?utm_source=hp https://example.com/news/
         https://example.com/news?fbclid=1#top].each do |href|
        it "rejects #{href} as self_link", :aggregate_failures do
          other = article_at['https://example.com/story-two']
          result = described_class.call([article_at[href], other], vocabulary:, url:)

          expect(result.articles).to eq([other])
          expect(result.drop_tallies).to include('self_link' => 1)
        end
      end

      it 'keeps a variant with a meaningful query param' do
        kept = article_at['https://example.com/news?id=1']

        expect(described_class.call([kept], vocabulary:, url:).articles).to eq([kept])
      end
    end

    it 'keeps only HTTP and HTTPS articles' do
      expect(cleaned).not_to include(articles[4])
    end

    it 'drops off-domain articles when keep_different_domain is omitted' do
      off_domain = Html2rss::Url.from_absolute('https://other.example/article3')
      article = instance_double(Html2rss::Article, scraper: semantic, valid?: true,
                                                   url: off_domain, title: 'Different Domain Article')

      expect(described_class.call([article], vocabulary:, url:).articles).to be_empty
    end

    context 'when keep_different_domain is false' do
      it 'removes articles from different domains' do
        expect(cleaned).not_to include(articles[3])
      end
    end

    context 'with a followed native feed on another domain' do
      subject(:result) { described_class.call(articles, vocabulary:, url:, feed_url:) }

      let(:url) { Html2rss::Url.from_absolute('https://example.com/show') }
      let(:feed_url) { Html2rss::Url.from_absolute('https://feeds.example.net/show.xml') }
      let(:articles) do
        { 'https://podhost.example.net/show/ep2' => Html2rss::AutoSource::Scraper::NativeFeed,
          'https://example.com/show/ep1' => Html2rss::AutoSource::Scraper::NativeFeed,
          'https://podhost.example.net/show/ep3' => Html2rss::AutoSource::Scraper::SemanticHtml,
          'https://cdn.audiohost.test/show/ep4' => Html2rss::AutoSource::Scraper::NativeFeed }.map do |link, scraper|
          Html2rss::Article.new(id: link, title: "Episode at #{link}", url: link, scraper:)
        end
      end

      it "keeps the feed's items linking to the page's or the feed's domain only", :aggregate_failures do
        expect(result.articles.map { _1.url.to_s }).to eq(%w[https://podhost.example.net/show/ep2
                                                             https://example.com/show/ep1])
        expect(result.drop_tallies).to eq('different_domain' => 2)
      end
    end

    context 'with followed-feed items that are files on a third domain' do
      subject(:result) do
        described_class.call(articles, vocabulary:, url: Html2rss::Url.from_absolute('https://example.com/show'),
                                       feed_url: Html2rss::Url.from_absolute('https://feeds.example.net/show.xml'))
      end

      let(:articles) do
        native = Html2rss::AutoSource::Scraper::NativeFeed
        [['own', 'ep5.mp3', native, nil, 'audio/mpeg'],
         ['card', 'ep8.mp3', Html2rss::AutoSource::Scraper::SemanticHtml, nil, 'audio/mpeg'],
         ['linked', 'ep5.mp3', native, 'https://cdn.audiohost.test/show/ep6', 'audio/mpeg'],
         ['doc', 'ep7.pdf', native, nil, 'application/pdf']].map do |id, file, scraper, link, type|
          file_url = Html2rss::Url.from_absolute("https://cdn.audiohost.test/show/#{file}")
          Html2rss::Article.new(id:, title: "Episode #{id} of the show", url: link || file_url, scraper:,
                                enclosures: [{ url: file_url, type: }])
        end
      end

      it 'keeps only the followed feed item that is its own audio file', :aggregate_failures do
        expect(result.articles.map(&:id)).to eq(%w[own])
        expect(result.drop_tallies).to eq('different_domain' => 3)
      end
    end

    context 'when keep_different_domain is true' do
      let(:keep_different_domain) { true }

      it 'keeps articles from different domains' do
        different_domain_article = articles[3]
        expect(cleaned).to include(different_domain_article)
      end
    end

    context 'when article hosts share a registrable domain' do
      let(:url) { Html2rss::Url.from_absolute('https://www.site.example/') }
      let(:articles) do
        [
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('https://news.site.example/story-one'),
                                             title: 'News Portal Story Title Words'),
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('https://film.site.example/story-two'),
                                             title: 'Film Portal Story Title Words'),
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('https://other.example/story-three'),
                                             title: 'Offsite Portal Story Title Words')
        ]
      end

      it 'keeps same-site portal hosts and still drops true off-site', :aggregate_failures do
        expect(cleaned.map { |article| article.url.host }).to contain_exactly('news.site.example', 'film.site.example')
        expect(result.drop_tallies['different_domain']).to eq(1)
      end
    end

    it 'rejects titles with fewer than three words' do
      expect(cleaned).not_to include(articles[5])
    end

    context 'with excluded destination classes' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com/') }
      let(:articles) do
        [
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('https://example.com/news/deep-story-slug-here'),
                                             title: 'Deep Story Slug Here Extra'),
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('https://example.com/dating/singles-in-berlin'),
                                             title: 'Singles In Berlin Find Love'),
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('https://example.com/dating/singleboerse-vergleich/partnersuche-ab-50'),
                                             title: 'Partnersuche Ab Fifty Years Old'),
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('https://example.com/jobs/stellenangebote/berlin'),
                                             title: 'Jobs Stellenangebote Berlin Extra'),
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('https://example.com/deals/weekend-tech-sale'),
                                             title: 'Weekend Tech Sale Offers Now'),
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('https://example.com/kreditkarten/news/amex-offer-slug'),
                                             title: 'Amex Offer Slug Extra Words'),
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('https://example.com/www.partner.example/energieloesungen/pv'),
                                             title: 'Partner Energy Solutions Extra Words'),
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('https://example.com/subscribe'),
                                             title: 'Subscribe To Our Newsletter Today'),
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('https://example.com/category/tech'),
                                             title: 'Tech Category Listing Page Words')
        ]
      end

      it 'hard-excludes commerce affiliate utility and taxonomy routes', :aggregate_failures do
        expect(cleaned.map { |article| article.url.to_s })
          .to eq(['https://example.com/news/deep-story-slug-here'])
        expect(result.drop_tallies['excluded_destination']).to be >= 1
      end
    end

    context 'with junk and acceptable titles' do
      let(:url) { Html2rss::Url.from_absolute('http://example.com/list') }
      let(:untitled) do
        [nil, '', " \n "].each_with_index.map do |title, index|
          Html2rss::Article.new(id: "u#{index}", title:, description: 'Card text', scraper: Html2rss::AutoSource::Scraper::Html,
                                url: Html2rss::Url.from_absolute("http://example.com/u#{index}"))
        end
      end

      # Table-driven keep/reject via public junk_reason + Cleanup.call (not private send).
      [
        { title: 'A valid title', reason: nil },
        { title: 'Getty Images', reason: :credit },
        { title: 'Photo: Reuters', reason: :credit },
        { title: 'lucy.smith.token', reason: :cms_token },
        { title: 'methode-article-slug', reason: :cms_token },
        { title: 'Reuters reports major breakthrough today', reason: nil },
        { title: 'Courtesy Pat Doe via pool camera', reason: :credit },
        { title: 'Courtesy Call Yields Breakthrough Deal', reason: nil },
        { title: 'US Navy/Handout/Reuters', reason: :credit },
        { title: "Analysis•\nSam Roe/Reuters", reason: :credit },
        { title: 'Live Updates• AFP desk report line', reason: :credit },
        { title: 'v_m_hw_pass', reason: :slug },
        { title: 'story-has-edit-branch', reason: :slug },
        { title: 'Created from Template ID TMG-44192 extra', reason: :template },
        { title: 'Clipped From Video', reason: :video_chrome },
        { title: 'Video• 2:23 Watch the full clip now', reason: :video_chrome },
        { title: 'Video: How the Fed raised rates today', reason: nil },
        { title: 'breakdancerin-raygun-geht-weiter-110168077', reason: :slug },
        { title: 'Breakdancerin Raygun Geht Weiter 110168077', reason: :titleized_path },
        { title: '2026 08 16 World Europe Some Article Slug', reason: :date_prefix },
        { title: 'Hello {{article_title}} world token', reason: :template },
        { title: 'Jobs in Berlin', reason: nil },
        { title: '5 Wahrheiten über die deutsche Leichtathletik', reason: nil },
        { title: '{text: "Poland election results surprise analysts"}', reason: :json_blob },
        { title: '{"text":"Onet widget headline extra words"}', reason: :json_blob },
        # First-match pin: agency-only credit beats slug shape for hyphenated CMS ids.
        { title: 'AFP', reason: :credit }
      ].each_with_index do |example, index|
        it "returns junk_reason #{example[:reason].inspect} for #{example[:title].inspect}" do
          expect(described_class.junk_reason(example[:title],
                                             vocabulary: Html2rss::Vocabulary[:all])).to eq(example[:reason])
        end

        # rubocop:disable-next RSpec/ExampleLength -- keep + reason tally contract
        it "keeps=#{example[:reason].nil?} for #{example[:title].inspect}", :aggregate_failures do
          article = instance_double(Html2rss::Article, scraper: semantic, valid?: true, title: example[:title],
                                                       url: Html2rss::Url.from_absolute("http://example.com/t#{index}"))
          call_result = described_class.call([article], vocabulary:, url:)
          expect(call_result.articles.map(&:title).include?(example[:title])).to eq(example[:reason].nil?)
          next if example[:reason].nil?

          expect(call_result.drop_tallies[example[:reason].to_s]).to eq(1)
        end
      end

      it 'has no junk reason for a missing title' do
        expect(described_class.junk_reason(nil, vocabulary: Html2rss::Vocabulary[:all])).to be_nil
      end

      it 'drops untitled page-derived items as blank_title', :aggregate_failures do
        call_result = described_class.call(untitled, vocabulary:, url:)
        expect(call_result.articles).to be_empty
        expect(call_result.drop_tallies['blank_title']).to eq(3)
      end

      # rubocop:disable-next RSpec/ExampleLength -- one untitled item per source kind + tally
      it 'keeps an untitled publisher feed item and drops an untitled heuristic one', :aggregate_failures do
        scraper = Html2rss::AutoSource::Scraper
        feed_post, card = { 'feed-post' => scraper::NativeFeed, 'card' => scraper::SemanticHtml }.map do |id, source|
          Html2rss::Article.new(id:, description: 'A short microblog post body', scraper: source,
                                url: Html2rss::Url.from_absolute("http://example.com/#{id}"))
        end
        call_result = described_class.call([feed_post, card], vocabulary:, url:)
        expect(call_result.articles).to eq([feed_post])
        expect(call_result.drop_tallies).to eq('blank_title' => 1)
      end
    end

    context 'with non-Latin titles' do
      let(:url) { Html2rss::Url.from_absolute('http://example.com/list') }
      let(:articles) do
        [
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('http://example.com/ru'),
                                             title: 'Привет мир сегодня'),
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('http://example.com/ar'),
                                             title: 'مرحبا بالعالم اليوم'),
          instance_double(Html2rss::Article, scraper: semantic,
                                             valid?: true,
                                             url: Html2rss::Url.from_absolute('http://example.com/zh'),
                                             title: '你好世界')
        ]
      end

      it 'counts Unicode words with the fixed three-word gate', :aggregate_failures do
        titles = cleaned.map(&:title)
        expect(titles).to include('Привет мир сегодня', 'مرحبا بالعالم اليوم')
        expect(titles).not_to include('你好世界')
        expect(result.drop_tallies['low_word_count']).to eq(1)
      end
    end
  end

  describe '.junk_reason table' do
    [
      { title: 'Read More', reason: :cta },
      { title: 'learn more', reason: :cta },
      { title: 'PDF', reason: :cta },
      { title: 'More about «Harbor ferry»', reason: :cta },
      { title: 'Mehr zu «Hafen»', reason: :cta },
      { title: 'En savoir plus sur «Port»', reason: :cta },
      { title: 'Altro su «Porto»', reason: :cta },
      { title: '「港」の続きを読む', reason: :cta },
      { title: 'Harbor ferry route returns', reason: nil }
    ].each do |example|
      it "returns junk_reason #{example[:reason].inspect} for #{example[:title].inspect}" do
        expect(described_class.junk_reason(example[:title],
                                           vocabulary: Html2rss::Vocabulary[:all])).to eq(example[:reason])
      end
    end
  end

  describe '.junk_reason' do
    it 'returns nil for a missing or blank title', :aggregate_failures do
      expect(described_class.junk_reason(nil, vocabulary: Html2rss::Vocabulary[:all])).to be_nil
      expect(described_class.junk_reason("   \t ", vocabulary: Html2rss::Vocabulary[:all])).to be_nil
    end

    it 'normalizes whitespace before matching' do
      expect(described_class.junk_reason("  Read \n more  ", vocabulary: Html2rss::Vocabulary[:all])).to eq(:cta)
    end

    it 'returns nil for an acceptable title' do
      expect(described_class.junk_reason('A Perfectly Normal Headline',
                                         vocabulary: Html2rss::Vocabulary[:all])).to be_nil
    end
  end

  describe '.title_reject_reason' do
    let(:vocabulary) { Html2rss::Vocabulary[:all] }

    it 'names the junk reason first, then a title below the word minimum, else nil', :aggregate_failures do
      expect(described_class.title_reject_reason('Created from Template ID 4242', vocabulary:)).to eq(:template)
      expect(described_class.title_reject_reason('Year 2026', vocabulary:)).to eq(:low_word_count)
      expect(described_class.title_reject_reason('A Perfectly Normal Headline', vocabulary:)).to be_nil
    end

    it 'rejects a missing title as low word count' do
      expect(described_class.title_reject_reason(nil, vocabulary:)).to eq(:low_word_count)
    end
  end

  describe '.call stray routes' do
    let(:base) { Html2rss::Url.from_absolute('https://example.com/') }
    let(:scraper) { Html2rss::AutoSource::Scraper::SemanticHtml }
    let(:paths) { (1..10).map { |n| "/news/story-slug-#{n}-#{20_000_000 + n}" } }

    def article(path, scraper: self.scraper, host: 'example.com', title: 'A Perfectly Normal Headline')
      Html2rss::Article.new(id: path, title:, description: 'Card text', scraper:,
                            url: Html2rss::Url.from_absolute("https://#{host}#{path}"))
    end

    def kept(*extra, **opts)
      list = (paths + extra).map { article(_1, **opts) }
      described_class.call(list, vocabulary:, url: base)
    end

    it 'drops a section link among id-bearing permalinks and tallies it', :aggregate_failures do
      result = kept('/news/more')

      expect(result.articles.map { _1.url.path }).to eq(paths)
      expect(result.drop_tallies['stray_route']).to eq(1)
    end

    it 'keeps an id-less long feature on an id-heavy page' do
      expect(kept('/features/the-long-read-on-x-and-y').articles.size).to eq(11)
    end

    it 'keeps a section page that is also an article carrying an id' do
      expect(kept('/news/live-coverage-hub-12345678').articles.size).to eq(11)
    end

    it 'keeps an off-site roundup link that carries an id' do
      list = paths.map { article(_1) } << article('/story/a-linked-post-9876543', host: 'blog.example.com')

      expect(described_class.call(list, vocabulary:, url: base).articles.size).to eq(11)
    end

    it 'keeps a feed-declared item without an id' do
      list = paths.map { article(_1) } << article('/news/short-slug', scraper: Html2rss::AutoSource::Scraper::NativeFeed,
                                                                      title: 'The feed headline of the day')

      expect(described_class.call(list, vocabulary:, url: base).articles.size).to eq(11)
    end
  end

  describe '.call excluded destination boundaries' do
    let(:base) { Html2rss::Url.from_absolute('https://example.com/') }
    let(:paths) do
      %w[/news/login /store/item-slug-name-here /video/some-title-goes-here-now /subscribe
         /a/b/newsletters/c /news/newsletters /press/newsletters/some-article-slug]
    end
    let(:articles) do
      paths.map do |path|
        instance_double(Html2rss::Article, scraper: semantic, valid?: true, url: Html2rss::Url.from_absolute("https://example.com#{path}"),
                                           title: 'Boundary Article Title Words')
      end
    end

    it 'keeps content paths and non-utility paths but drops high-confidence utility routes', :aggregate_failures do
      kept = described_class.call(articles, vocabulary:, url: base).articles.map { _1.url.path }

      expect(kept).to eq(%w[/news/login /store/item-slug-name-here /video/some-title-goes-here-now
                            /news/newsletters /press/newsletters/some-article-slug])
    end
  end
end

# rubocop:enable RSpec/MultipleMemoizedHelpers
