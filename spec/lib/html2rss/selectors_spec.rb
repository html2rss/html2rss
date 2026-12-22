# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Selectors do
  subject(:instance) { described_class.new(response, selectors:, time_zone:, vocabulary: Html2rss::Vocabulary[nil]) }

  let(:response) { Html2rss::RequestService::Response.new url: 'http://example.com', headers: { 'content-type': 'text/html' }, body: }
  let(:selectors) do
    {
      items: { selector: 'article' },
      title: { selector: 'h1' }
    }
  end

  let(:time_zone) { 'UTC' }
  let(:body) do
    <<~HTML
      <html><body>
        <article><h1>article1</h1><a href="/article1">More</a></article>
        <article><h1>article2</h1><a href="/article2">More</a></article>
      </body></html>
    HTML
  end

  describe 'a stated future date' do
    let(:selectors) do
      { items: { selector: 'article', enhance: false }, title: { selector: 'h1' },
        url: { selector: 'a', extractor: 'href' }, published_at: { selector: 'time' } }
    end
    let(:next_year) { Date.today.year + 1 }
    let(:body) do
      "<html><body><article><h1>Event</h1><a href='/e'>More</a><time>#{next_year}-06-01</time></article></body></html>"
    end

    it 'keeps a configured published_at dated next year' do
      expect(instance.articles.first.published_at.to_date).to eq(Date.new(next_year, 6, 1))
    end
  end

  describe 'a time element read through its datetime attribute' do
    let(:selectors) do
      { items: { selector: 'article', enhance: false }, title: { selector: 'h1' },
        url: { selector: 'a', extractor: 'href' },
        published_at: { selector: 'time', extractor: 'attribute', attribute: 'datetime',
                        post_process: [{ name: 'parse_time' }] } }
    end

    def published_for(time)
      Html2rss::Selectors.new(
        Html2rss::RequestService::Response.new(
          url: 'http://example.com', headers: { 'content-type': 'text/html' },
          body: "<html><body><article><h1>T</h1><a href='/a'>More</a>#{time}</article></body></html>"
        ), selectors:, time_zone: 'UTC', vocabulary: Html2rss::Vocabulary[nil]
      ).articles.first.published_at
    end

    it 'parses a valid datetime and ignores the text' do
      expect(published_for('<time datetime="2019-07-02T10:00:00Z">July 1, 2019</time>').to_s)
        .to eq('2019-07-02T10:00:00+00:00')
    end

    it 'parses the element text when the datetime is invalid', :aggregate_failures do
      ['garbage', '2019-7-1', '2019-02-30', ' 2019-07-02 '].each do |value|
        expect(published_for(%(<time datetime="#{value}">July 1, 2019</time>)).to_date).to eq(Date.new(2019, 7, 1))
      end
    end
  end

  describe 'a malformed link among valid items' do
    ['http://exa mple.com/x', 'http://[bad/x', 'http://a..b/x'].each do |bad|
      context "when one item links to #{bad.inspect}" do
        let(:selectors) do
          { items: { selector: 'article', enhance: false }, title: { selector: 'h1' },
            url: { selector: 'a', extractor: 'href' },
            image: { selector: 'img', extractor: 'attribute', attribute: 'src' } }
        end
        let(:body) do
          <<~HTML
            <html><body>
              <article><h1>one</h1><a href="/one">More</a><img src="/one.png"></article>
              <article><h1>broken</h1><a href="#{bad}">More</a><img src="#{bad}"></article>
              <article><h1>two</h1><a href="/two">More</a><img src="/two.png"></article>
            </body></html>
          HTML
        end

        it 'still builds the valid items' do
          expect(instance.articles.map { _1.url.to_s }).to include('http://example.com/one', 'http://example.com/two')
        end
      end
    end
  end

  describe 'default items selector' do
    let(:body) do
      <<~HTML
        <html><body>
          <a href="/posts/real">Real story</a>
          <a href="#">Top</a>
          <a href="javascript:void(0)">Popup</a>
          <a href="mailto:ed@example.com">Email</a>
        </body></html>
      HTML
    end

    context 'when the items selector is the default spelling' do
      let(:selectors) { { items: { selector: described_class::DEFAULT_ITEMS_SELECTOR, enhance: false } } }

      it 'admits only the permalink, not junk-scheme anchors' do
        expect(instance.articles.map { |article| article.url.to_s }).to eq(['http://example.com/posts/real'])
      end
    end

    context 'when the items selector is blank' do
      let(:selectors) { { items: { selector: '   ', enhance: false } } }

      it 'expands like the default and drops junk-scheme anchors' do
        expect(instance.articles.map { |article| article.url.to_s }).to eq(['http://example.com/posts/real'])
      end
    end

    context 'when the items selector is an explicit a' do
      let(:selectors) { { items: { selector: 'a', enhance: false } } }

      it 'still admits mailto and fragment anchors, but drops the one with no resolvable url' do
        urls = instance.articles.map { |article| article.url.to_s }

        expect(urls).to eq(['http://example.com/posts/real', 'http://example.com/#', 'mailto:ed@example.com'])
      end
    end
  end

  describe '#articles' do
    subject(:titles) { instance.articles.map(&:title) }

    before { selectors[:url] = { selector: 'a', extractor: 'href' } }

    it 'returns the articles' do
      expect(titles).to eq(%w[article1 article2])
    end

    context 'when the order is set to reverse' do
      before { selectors[:items][:order] = 'reverse' }

      it 'reverses the articles' do
        expect(titles).to eq(%w[article2 article1])
      end
    end

    context 'when items.exclude is set' do
      let(:body) do
        <<~HTML
          <html><body>
            <article><h1>keep1</h1><a href="/keep1">More</a></article>
            <article class="ad"><h1>ad</h1><a href="/ad">More</a></article>
            <article><h1>keep2</h1><a href="/keep2">More</a><span class="ad">x</span></article>
            <article><h1>keep3</h1><a href="/keep3">More</a></article>
          </body></html>
        HTML
      end

      before { selectors[:items][:exclude] = '.ad' }

      it 'drops items that match or contain a match', :aggregate_failures do
        expect(titles).to eq(%w[keep1 keep3])
      end
    end

    context 'when selectors include pagination metadata' do
      before { selectors[:items][:pagination] = { max_pages: 3 } }

      it 'still extracts only from the current response' do
        expect(titles).to eq(%w[article1 article2])
      end
    end
  end

  describe '#each' do
    context 'when an item has no resolvable link' do
      let(:selectors) { { items: { selector: 'article', enhance: true } } }
      let(:body) do
        <<~HTML
          <html><body>
            <article id="story-7"><h1>Id Only Article</h1><p>Teaser text</p></article>
            <article id="story-8"><h1>Linked Article</h1><a href="/linked#frag">More</a></article>
          </body></html>
        HTML
      end

      it 'skips the link-less item and keeps the linked one', :aggregate_failures do
        expect(instance.articles.map(&:title)).to eq(['Linked Article'])
        expect(instance.articles.map { _1.url.to_s }).to eq(['http://example.com/linked'])
      end

      it 'derives the linked item guid from its url and id' do
        expect(instance.articles.first.guid).to eq(Zlib.crc32('http://example.com/linked#!/story-8').to_s(36))
      end

      it 'tallies the dropped item as missing_url' do
        instance.articles

        expect(instance.admission_drops).to eq('missing_url' => 1)
      end
    end

    it 'returns an Enumerator over the articles if no block is given', :aggregate_failures do
      selectors[:url] = { selector: 'a', extractor: 'href' }

      expect(instance.each).to be_a(Enumerator)
      expect(instance.each.map(&:title)).to eq(%w[article1 article2])
    end

    it 'counts the dropped items of the last iteration only' do
      selectors[:url] = { selector: 'a.missing' }
      2.times { instance.each.to_a }

      expect(instance.admission_drops).to eq('missing_url' => 2)
    end

    it 'tags each article with the Selectors scraper' do
      selectors[:url] = { selector: 'a', extractor: 'href' }

      expect(instance.each.map(&:scraper)).to all(eq(described_class))
    end

    it 'yields the articles to given block' do
      selectors[:url] = { selector: 'a', extractor: 'href' }

      expect { |b| instance.each(&b) }.to yield_successive_args(
        Html2rss::Article,
        Html2rss::Article
      )
    end
  end

  describe '#admission_drops' do
    context 'when every item is linked' do
      it 'reports no admission drops', :aggregate_failures do
        selectors[:url] = { selector: 'a', extractor: 'href' }
        instance.articles

        expect(instance.admission_drops).to eq({})
        expect(instance.admission_drops).to be_frozen
      end
    end

    context 'when items.exclude drops items' do
      let(:body) { '<html><body><article class="ad"><h1>a</h1></article><article><h1>b</h1></article></body></html>' }

      before { selectors.merge!(url: { selector: 'a.missing' }, items: { selector: 'article', exclude: '.ad' }) }

      it 'tallies them next to the missing-url drops', :aggregate_failures do
        instance.articles

        expect(instance.admission_drops).to eq('missing_url' => 1, 'excluded_by_selector' => 1)
        expect(instance.admission_drops).to be_frozen
      end
    end

    context 'when the url selector matches nothing' do
      let(:selectors) { { items: { selector: 'article' }, title: { selector: 'h1' }, url: { selector: 'a.missing' } } }

      it 'drops each item and tallies them', :aggregate_failures do
        expect(instance.articles).to be_empty
        expect(instance.admission_drops).to eq('missing_url' => 2)
        expect(instance.admission_drops).to be_frozen
      end

      it 'restarts the tally on a second iteration' do
        instance.each.to_a
        instance.each.to_a

        expect(instance.admission_drops).to eq('missing_url' => 2)
      end
    end
  end

  describe '#resolve_url_value' do
    context 'when the url selector is an href extractor' do
      it 'does not resolve the already absolute url a second time', :aggregate_failures do
        selectors[:url] = { selector: 'a', extractor: 'href' }
        instance
        allow(Html2rss::Url).to receive(:resolve_web).and_call_original

        expect(instance.articles.map { _1.url.to_s }).to eq(%w[http://example.com/article1 http://example.com/article2])
        expect(Html2rss::Url).to have_received(:resolve_web).twice # the href extractor only, once per item
      end
    end

    context 'when the url is a relative static value' do
      let(:selectors) do
        { items: { selector: 'article' }, title: { selector: 'h1' }, url: { extractor: 'static', static: '/rel' } }
      end

      it 'resolves it against the page url like an href', :aggregate_failures do
        expect(instance.articles.map { _1.url.to_s }).to eq(%w[http://example.com/rel http://example.com/rel])
        expect(instance.admission_drops).to eq({})
      end
    end

    context 'when the url is an absolute static value' do
      let(:selectors) do
        { items: { selector: 'article' }, url: { extractor: 'static', static: 'https://other.example/a' } }
      end

      it 'keeps it' do
        expect(instance.articles.first.url.to_s).to eq('https://other.example/a')
      end
    end

    context 'when the url is a static value that is no web reference' do
      let(:selectors) do
        { items: { selector: 'article' }, url: { extractor: 'static', static: 'mailto:a@example.com' } }
      end

      it 'passes it on unresolved' do
        expect(instance.articles.first.url.to_s).to eq('mailto:a@example.com')
      end
    end

    context 'when the url selector uses the text extractor' do
      let(:selectors) do
        { items: { selector: 'article' }, title: { selector: 'h1' },
          url: { selector: 'span.u', extractor: 'text' } }
      end

      {
        '/rel' => 'https://example.com/rel',
        'rel/x' => 'https://example.com/news/rel/x',
        'https://example.com/abs' => 'https://example.com/abs',
        'https://example.com/two (archived)' => 'https://example.com/two',
        'Read more: https://example.com/one' => 'https://example.com/one',
        'see /three' => nil,
        'javascript:void(0)' => nil
      }.each do |text_value, expected|
        it "maps #{text_value.inspect} to #{expected.inspect}", :aggregate_failures do # rubocop:disable RSpec/ExampleLength
          response = Html2rss::RequestService::Response.new(
            url: 'https://example.com/news/', headers: { 'content-type': 'text/html' },
            body: %(<html><body><article><h1>t</h1><span class="u">#{text_value}</span></article></body></html>)
          )
          selectors_instance = described_class.new(response, selectors:, time_zone:, vocabulary: Html2rss::Vocabulary[nil])

          expect(selectors_instance.articles.first&.url&.to_s).to eq(expected)
          expect(selectors_instance.admission_drops).to eq(expected ? {} : { 'missing_url' => 1 })
        end
      end
    end
  end

  describe 'article extraction' do
    context 'when title is static and description the html of <body>' do
      # Issue was reported at: https://github.com/html2rss/html2rss/issues/157
      let(:selectors) do
        {
          items: { selector: 'html' },
          title: { extractor: 'static', static: 'Test string' },
          url: { extractor: 'static', static: 'https://example.com/post' },
          description: { extractor: 'html', selector: 'body' }
        }
      end

      let(:body) do
        <<~HTML
          <html><body>
            <main>
              <h1>article1</h1>
              <script>alert('');</script>
            </main>
          </body></html>
        HTML
      end

      # The HTML5 tree keeps the whitespace text node after </main> that libxml2 dropped.
      it 'yields the articles with the static title and the <body> as description' do
        expect(instance.articles.first).to have_attributes(
          title: 'Test string',
          description: "<body>\n  <main>\n    <h1>article1</h1>\n    <script>alert('');</script>\n  </main>\n\n</body>"
        )
      end
    end

    context 'when the page exposes relative item links' do
      let(:selectors) do
        {
          items: { selector: 'article' },
          title: { selector: 'h1' },
          url: { selector: 'a', extractor: 'href' }
        }
      end
      let(:body) do
        <<~HTML
          <html><body><article><h1>article1</h1><a href="article1">Read</a></article></body></html>
        HTML
      end

      it 'resolves item links against the current page url' do
        expect(instance.articles.map { |article| article.url.to_s }).to eq(['http://example.com/article1'])
      end
    end

    context 'when items selector is an anchor element and url selector is omitted' do
      let(:selectors) do
        {
          items: { selector: 'a.card', enhance: false },
          title: { selector: 'h3' }
        }
      end
      let(:body) do
        <<~HTML
          <html><body>
            <a class="card" href="/posts/first"><h3>First Post</h3></a>
            <a class="card" href="/posts/second"><h3>Second Post</h3></a>
          </body></html>
        HTML
      end

      it 'automatically extracts the url from the anchor href attribute', :aggregate_failures do
        urls = instance.articles.map { |article| article.url.to_s }
        expect(urls).to eq(%w[http://example.com/posts/first http://example.com/posts/second])
      end
    end

    context 'when an enclosure selector is configured' do
      let(:selectors) do
        {
          items: { selector: 'article', enhance: false },
          title: { selector: 'h1' },
          url: { extractor: 'static', static: 'https://example.com/post' },
          enclosure: {
            selector: 'audio',
            extractor: 'attribute',
            attribute: 'src',
            content_type: 'audio/mpeg'
          }
        }
      end
      let(:body) do
        <<~HTML
          <html><body>
            <article>
              <h1>episode</h1>
              <audio src="/media/episode.mp3"></audio>
              <img src="/media/cover.jpg" alt="cover">
            </article>
          </body></html>
        HTML
      end

      it 'maps selector :enclosure onto Article :enclosures', :aggregate_failures do
        article = instance.articles.first

        expect(article.enclosures.size).to eq(1)
        expect(article.enclosures.first.url.to_s).to eq('http://example.com/media/episode.mp3')
        expect(article.enclosures.first.type).to eq('audio/mpeg')
      end
    end

    context 'when the enclosure selector picks an image and no image selector is configured' do
      let(:selectors) do
        { items: { selector: 'article', enhance: false }, title: { selector: 'h1' },
          url: { extractor: 'static', static: 'https://example.com/post' },
          enclosure: { selector: 'img', extractor: 'attribute', attribute: 'src' } }
      end
      let(:body) { '<html><body><article><h1>Harbor</h1><img src="/media/harbor.jpg"></article></body></html>' }

      it 'makes that image the item image, shown in the description, never the RSS enclosure', :aggregate_failures do
        article = instance.articles.first
        description = Html2rss::FeedBuilder::ItemPresentation.description_for(article)

        expect(article.image.to_s).to eq('http://example.com/media/harbor.jpg')
        expect(description).to start_with('<img src="http://example.com/media/harbor.jpg"')
        expect(Html2rss::FeedBuilder::ItemPresentation.rss_enclosure_for(article)).to be_nil
      end
    end

    context 'when an enhanced card yields several enclosures' do
      let(:selectors) { { items: { selector: 'article', enhance: true }, title: { selector: 'h1' } } }
      let(:body) do
        <<~HTML
          <html><body><article>
            <h1>Episode with notes</h1><a href="/episodes/1">Read</a>
            <img src="/media/cover.jpg"><audio src="/media/episode.mp3"></audio><a href="/media/notes.pdf">Notes</a>
          </article></body></html>
        HTML
      end

      it 'renders only the audio player in the description', :aggregate_failures do
        article = instance.articles.first
        description = Nokogiri::HTML5.fragment(Html2rss::FeedBuilder::ItemPresentation.description_for(article))

        expect(article.enclosures.size).to eq(3)
        expect(description.css('img, audio, video, iframe').map(&:name)).to eq(['audio'])
      end
    end
  end

  describe 'configured titles' do
    let(:body) do
      '<article><h1>  10:00 Budget vote </h1><a href="/budget">More</a></article>'
    end

    [true, false].each do |enhance|
      it "keeps a selected title verbatim apart from whitespace with enhance: #{enhance}" do
        selectors[:items][:enhance] = enhance
        selectors[:url] = { selector: 'a', extractor: 'href' }

        expect(instance.articles.map(&:title)).to eq(['10:00 Budget vote'])
      end
    end

    context 'when the item also carries a kicker' do
      let(:body) do
        '<article><span class="kicker">Council</span><h1>10:00 Budget vote</h1><a href="/budget">More</a></article>'
      end

      it 'does not prefix the selected title with the kicker the enhance pass finds' do
        selectors[:items][:enhance] = true

        expect(instance.articles.map(&:title)).to eq(['10:00 Budget vote'])
      end
    end
  end

  describe '#each_enhance_pair' do
    before { selectors[:items][:enhance] = true }

    context 'when an item has no resolvable link' do
      let(:selectors) { { items: { selector: 'article', enhance: true } } }
      let(:body) do
        <<~HTML
          <html><body>
            <article id="story-7"><h1>Id Only Article</h1><p>Teaser text</p></article>
            <article id="story-8"><h1>Linked Article</h1><a href="/linked#frag">More</a></article>
          </body></html>
        HTML
      end

      it 'leaves the yielded baseline without the enhanced keys' do
        baseline, enhanced, = instance.each_enhance_pair.first

        expect(enhanced.keys - baseline.keys).not_to be_empty
      end

      it 'yields every item as an enhance pair by default' do
        expect(instance.each_enhance_pair.count).to eq(2)
      end

      it 'leaves the unlinked item out of the enhance pairs when linked_only', :aggregate_failures do
        pairs = instance.each_enhance_pair(linked_only: true).to_a

        expect(pairs.size).to eq(1)
        expect(pairs.first.last['id']).to eq('story-8')
      end

      it 'keeps the linked_only choice on the returned enumerator' do
        expect(instance.each_enhance_pair(linked_only: true).count).to eq(1)
      end
    end

    it 'enhances empty baselines with semantic extraction', :aggregate_failures do
      baseline, enhanced, = instance.each_enhance_pair.first

      expect(baseline).to include(:title)
      expect(enhanced).to include(:title, :url)
    end

    context 'when selector/key is already present in the baseline' do
      let(:selectors) do
        {
          items: { selector: 'article', enhance: true },
          title: { extractor: 'static', static: 'Selected Article1 Headline' }
        }
      end

      it 'does not override the existing value' do
        _baseline, enhanced, = instance.each_enhance_pair.first
        expect(enhanced[:title]).to eq('Selected Article1 Headline')
      end
    end

    context 'when the page language is Chinese' do
      subject(:instance) do
        described_class.new(response, selectors:, time_zone:, vocabulary: Html2rss::Vocabulary[:zh])
      end

      let(:body) do
        <<~HTML
          <html lang="zh-Hant"><body>
            <article><a href="/a"><h1>港口重新開放</h1></a><p>写真</p><p>2024-03-12 | 独自</p></article>
          </body></html>
        HTML
      end
      let(:selectors) { { items: { selector: 'article', enhance: true }, url: { selector: 'a', extractor: 'href' } } }

      it 'keeps a bare 写真 line as a word and reads a dated 独自 chip as a date', :aggregate_failures do
        _baseline, enhanced, = instance.each_enhance_pair.first

        expect(enhanced[:description]).to eq('写真')
        expect(enhanced[:published_at]).to eq(DateTime.parse('2024-03-12T00:00:00Z'))
      end
    end

    describe 'an item the page document has no node for' do
      let(:selectors) { { items: { selector: '.i', enhance: true } } }
      let(:articles_for) do
        lambda do |html|
          response = Html2rss::RequestService::Response.new(url: 'http://example.com',
                                                            headers: { 'content-type': 'text/html' }, body: html)
          described_class.new(response, selectors:, time_zone:, vocabulary: Html2rss::Vocabulary[nil]).articles
        end
      end

      it 'keeps a selected template, read through its content, beside a normal item', :aggregate_failures do
        page = '<html><body><template class="i"><a href="/t">T</a><p>d</p></template>' \
               '<div class="i"><a href="/a">A</a></div></body></html>'
        articles = articles_for.call(page)

        expect(articles.map { [_1.title, _1.url.to_s] }).to eq([['T', 'http://example.com/t'],
                                                                ['A', 'http://example.com/a']])
      end

      it 'keeps a lone selected template' do
        articles = articles_for.call('<html><body><template class="i"><a href="/t">T</a></template></body></html>')

        expect(articles.map(&:title)).to eq(['T'])
      end

      {
        'inside a template' => '<html><body><template>%<item>s</template></body></html>',
        'after the closing html tag' => '<html><body><p>x</p></body></html>%<item>s',
        'beside a listed one' => '<html><body>%<item>s<template>%<other>s</template></body></html>'
      }.each do |name, page|
        it "keeps and fills an item #{name}", :aggregate_failures do
          articles = articles_for.call(format(page, item: '<div class="i"><a href="/a">A</a></div>',
                                                    other: '<div class="i"><a href="/b">B</a></div>'))

          expect(articles.map { [_1.title, _1.url.to_s] }).to include(['A', 'http://example.com/a'])
          expect(articles.size).to eq(page.scan(/%<(?:item|other)>s/).size)
        end
      end
    end

    context 'when the container has no anchor tag' do
      let(:body) do
        <<~HTML
          <html><body><article><h1>No Link Article</h1><p>Teaser text</p></article></body></html>
        HTML
      end

      it 'enhances a link-less item with its first text and no url', :aggregate_failures do
        _baseline, enhanced, = instance.each_enhance_pair.first
        expect(enhanced[:title]).to eq('No Link Article')
        expect(enhanced).not_to have_key(:url)
      end

      it 'omits fields the extractor could not fill instead of storing nil' do
        _baseline, enhanced, = instance.each_enhance_pair.first

        expect(enhanced.compact).to eq(enhanced)
      end
    end

    context 'when the item is an anchor with an empty href' do
      let(:selectors) { { items: { selector: 'a.card', enhance: true }, title: { selector: 'h3' } } }
      let(:body) { '<html><body><a class="card" href=""><h3>Empty Href Title</h3></a></body></html>' }

      it 'leaves the url nil instead of generating a fragment url' do
        _baseline, enhanced, = instance.each_enhance_pair.first

        expect(enhanced[:url]).to be_nil
      end
    end

    context 'when all enhanceable fields are already extracted' do
      let(:selectors) do
        {
          items: { selector: 'article', enhance: true },
          title: { extractor: 'static', static: 'Selected title' },
          url: { extractor: 'static', static: 'https://example.com/selected' },
          description: { extractor: 'static', static: 'Selected description' },
          published_at: { extractor: 'static', static: 'Mon, 01 Jul 2019 12:00:00 +0000' },
          enclosure: { extractor: 'static', static: 'https://example.com/file.mp3', content_type: 'audio/mpeg' },
          categories: %i[category],
          category: { extractor: 'static', static: 'News' }
        }
      end

      it 'does not read the item and keeps the baseline', :aggregate_failures do
        allow(Html2rss::AutoSource::ArticleExtractor::Item).to receive(:call)

        _baseline, enhanced, = instance.each_enhance_pair.first

        expect(Html2rss::AutoSource::ArticleExtractor::Item).not_to have_received(:call)
        expect(enhanced).to include(:title, :url, :description)
      end
    end

    context 'when leftover contains a naive date' do
      let(:time_zone) { 'Europe/Berlin' }
      let(:body) do
        <<~HTML
          <html><body>
            <article>
              <h1>Dated leftover article</h1>
              <a href="/article1">More</a>
              <span>12 March 2024</span>
            </article>
          </body></html>
        HTML
      end

      it 'localizes leftover dates with the channel time_zone', :aggregate_failures do
        _baseline, enhanced, = instance.each_enhance_pair.first
        expect(enhanced[:published_at]).to be_a(DateTime)
        expect(enhanced[:published_at].zone).to eq('+01:00')
      end
    end
  end

  describe '#select' do
    subject(:value) { instance.select(:title, item) }

    let(:item) { Nokogiri::HTML5(body).at('article:first') }

    it 'returns the selected value' do
      expect(value).to eq('article1')
    end

    context 'when selecting :url on an anchor element without an explicit url selector' do
      subject(:value) { instance.select(:url, item).to_s }

      let(:item) { Nokogiri::HTML5(body).at('a') }
      let(:body) { '<html><body><a href="/target">Item</a></body></html>' }

      it 'extracts and resolves the url directly from the item element' do
        expect(value).to eq('http://example.com/target')
      end
    end

    context 'when name is not a referencing a selector' do
      subject(:value) { instance.select(:unknown, item) }

      it 'raises an error' do
        expect { value }.to raise_error(described_class::InvalidSelectorName, "Selector for 'unknown' is not defined.")
      end
    end

    context 'when a template nested select resolves relative urls' do
      subject(:value) do
        instance.select(:title, item, base_url: 'https://other.example/section/').to_s
      end

      let(:selectors) do
        {
          items: { selector: 'article' },
          path: { selector: 'a', extractor: 'href' },
          title: {
            selector: 'h1',
            # rubocop:disable-next Style/FormatStringToken -- template post-processor uses %{key}
            post_process: { name: 'template', string: '%{path}' }
          }
        }
      end
      let(:body) do
        <<~HTML
          <html><body><article><h1>Title</h1><a href="/item">x</a></article></body></html>
        HTML
      end

      it 'honors the per-call base_url for nested template selects' do
        expect(value).to eq('https://other.example/item')
      end
    end

    context 'when selecting categories' do
      let(:item) { Nokogiri::HTML5(body).at('article') }
      let(:body) do
        <<~HTML
          <html><body>
            <article>
              <span class="category">News</span>
              <div class="tags"><a href="/t/ruby">Ruby</a><a href="/t/rss">RSS</a></div>
            </article>
          </body></html>
        HTML
      end

      # rubocop:disable-next RSpec/ExampleLength
      it 'flattens single- and multi-node category selectors into discrete strings' do
        selectors.merge!(
          category: { selector: '.category' },
          tags: { selector: '.tags a', extractor: 'text' },
          categories: %i[category tags]
        )

        expect(instance.select(:categories, item)).to eq(%w[News Ruby RSS])
      end

      it 'accepts category selector names given as strings' do
        selectors.merge!(category: { selector: '.category' }, categories: %w[category])

        expect(instance.select(:categories, item)).to eq(%w[News])
      end

      it 'returns an empty list when a category selector yields nil' do
        selectors.merge!(tags: { selector: '.nomatch', extractor: 'href' }, categories: %i[tags])

        expect(instance.select(:categories, item)).to eq([])
      end

      it 'returns an empty list when a referenced category selector has no config' do
        selectors.merge!(tags: nil, categories: %i[tags])

        expect(instance.select(:categories, item)).to eq([])
      end

      it 'returns an empty list when a referenced category selector is missing' do
        selectors[:categories] = %i[missing]

        expect(instance.select(:categories, item)).to eq([])
      end

      # rubocop:disable-next RSpec/ExampleLength
      it 'applies post_process steps on multi-node category extracts' do
        selectors.merge!(
          tags: {
            selector: '.tags a',
            extractor: 'text',
            post_process: { name: 'gsub', pattern: 'R', replacement: 'r' }
          },
          categories: %i[tags]
        )

        expect(instance.select(:categories, item)).to eq(%w[ruby rSS])
      end
    end

    context 'when a multi-node category selector resolves hrefs against the page url' do
      subject(:categories) { instance.select(:categories, item, base_url: 'http://other.test/dir/') }

      let(:item) { Nokogiri::HTML5('<article><div class="tags"><a href="x">A</a><a href="y">B</a></div></article>').at('article') }
      let(:selectors) do
        { items: { selector: 'article', enhance: false }, tags: { selector: '.tags a', extractor: 'href' },
          categories: %i[tags] }
      end

      it 'uses the base url of the extraction scope' do
        expect(categories).to eq(%w[http://other.test/dir/x http://other.test/dir/y])
      end
    end

    context 'when the enclosure selector has post_process steps' do
      subject(:enclosure) { instance.select(:enclosure, item) }

      let(:item) { Nokogiri::HTML5('<article><audio src="/a.mp3"></audio></article>').at('article') }
      let(:selectors) do
        {
          items: { selector: 'article', enhance: false },
          enclosure: { selector: 'audio', extractor: 'attribute', attribute: 'src', content_type: 'audio/mpeg',
                       post_process: { name: 'gsub', pattern: 'a.mp3', replacement: 'b.mp3' } }
        }
      end

      it 'applies them before resolving the url', :aggregate_failures do
        expect(enclosure[:url].to_s).to eq('http://example.com/b.mp3')
        expect(enclosure[:type]).to eq('audio/mpeg')
      end
    end

    context 'when a category selector names an unknown post processor' do
      let(:item) { Nokogiri::HTML5('<article><b>x</b></article>').at('article') }
      let(:selectors) do
        { items: { selector: 'article', enhance: false },
          tags: { selector: 'b', post_process: { name: 'nope' } }, categories: %i[tags] }
      end

      it 'raises when the selectors are built' do
        expect { instance }.to raise_error(Html2rss::Selectors::PostProcessors::UnknownPostProcessorName)
      end
    end

    context 'when a multi-node category selector yields blank text' do
      subject(:categories) { instance.select(:categories, item) }

      let(:item) { Nokogiri::HTML5(body).at('article') }
      let(:body) do
        '<html><body><article><div class="tags">' \
          '<a href="/t/ruby">Ruby</a><a href="/t/blank"> </a></div></article></body></html>'
      end
      let(:selectors) do
        { items: { selector: 'article', enhance: false }, tags: { selector: '.tags a' }, categories: %i[tags] }
      end

      it 'keeps only the non-blank category text' do
        expect(categories).to eq(%w[Ruby])
      end
    end

    context 'when a multi-node category selector extracts hrefs' do
      subject(:categories) { instance.select(:categories, item) }

      let(:item) { Nokogiri::HTML5(body).at('article') }
      let(:body) do
        '<html><body><article><div class="tags">' \
          '<a href="/t/ruby">Ruby</a><a href="/t/rss">RSS</a></div></article></body></html>'
      end
      let(:selectors) do
        {
          items: { selector: 'article', enhance: false },
          tags: { selector: '.tags a', extractor: 'href' },
          categories: %i[tags]
        }
      end

      it 'returns each resolved url as a string' do
        expect(categories).to eq(['http://example.com/t/ruby', 'http://example.com/t/rss'])
      end
    end

    context 'when a multi-node category selector yields raw static values' do
      subject(:categories) { instance.select(:categories, item) }

      let(:item) { Nokogiri::HTML5(body).at('article') }
      let(:body) do
        '<html><body><article><div class="tags">' \
          '<a href="/t/ruby">Ruby</a><a href="/t/rss">RSS</a></div></article></body></html>'
      end
      let(:selectors) do
        {
          items: { selector: 'article', enhance: false },
          tags: { selector: '.tags a', extractor: 'static', static: [' News ', nil, ' ', 42, 'Tech '] },
          categories: %i[tags]
        }
      end

      it 'trims each value, drops nil and blank entries, and stringifies the rest' do
        expect(categories).to eq(%w[News 42 Tech News 42 Tech])
      end
    end

    context 'when category selectors are not backed by matched nodes' do
      subject(:categories) { instance.select(:categories, item) }

      let(:item) { Nokogiri::HTML5(body).at('article') }
      let(:body) { '<html><body><article><h1>x</h1></article></body></html>' }
      let(:selectors) do
        {
          items: { selector: 'article', enhance: false },
          fallback: { selector: '.nomatch', extractor: 'static', static: 'Fallback' },
          listed: { extractor: 'static', static: %w[A B] },
          categories: %i[fallback listed]
        }
      end

      it 'keeps the configured static values as-is' do
        expect(categories).to eq(%w[Fallback A B])
      end
    end

    context 'when selecting a guid from another selector' do
      subject(:value) { instance.select(:guid, item) }

      let(:item) { Nokogiri::HTML5(body).at('article:first') }
      let(:selectors) { { items: { selector: 'article', enhance: false }, title: { selector: 'h1' }, guid: %i[title] } }

      it 'returns the referenced values as a list' do
        expect(value).to eq(%w[article1])
      end
    end

    context 'when selecting an enclosure' do
      subject(:value) { instance.select(:enclosure, item) }

      let(:item) { Nokogiri::HTML5(body).at('article') }
      let(:body) { '<html><body><article><h1>x</h1><a href="/a.mp3">mp3</a></article></body></html>' }
      let(:selectors) do
        {
          items: { selector: 'article', enhance: false },
          url: { extractor: 'static', static: 'https://example.com/post' },
          enclosure: { selector: 'a', extractor: 'href', content_type: 'audio/mpeg' }
        }
      end

      it 'resolves the url and carries the configured content type', :aggregate_failures do
        expect(value[:url].to_s).to eq('http://example.com/a.mp3')
        expect(value[:type]).to eq('audio/mpeg')
      end

      it 'returns nil when the enclosure value is blank' do
        selectors[:enclosure] = { extractor: 'static', static: ' ' }

        expect(value).to be_nil
      end

      it 'returns nil when the enclosure value is no http(s) URL', :aggregate_failures do
        ['javascript:alert(1)//a.mp3', 'data:audio/mpeg;base64,AAAA', 'ftp://example.com/a.mp3'].each do |static|
          selectors[:enclosure] = { extractor: 'static', static:, content_type: 'audio/mpeg' }

          engine = described_class.new(response, selectors:, time_zone: 'UTC', vocabulary: Html2rss::Vocabulary[nil])
          expect(engine.select(:enclosure, item)).to be_nil
        end
      end

      it 'keeps a non-web href out of the article and its description', :aggregate_failures do
        page = Html2rss::RequestService::Response.new(url: response.url, headers: response.headers,
                                                      body: body.sub('/a.mp3', 'javascript:alert(1)//a.mp3'))
        article = described_class.new(page, selectors:, time_zone: 'UTC', vocabulary: Html2rss::Vocabulary[nil]).articles.first

        expect(article.enclosures).to eq([])
        expect(Html2rss::FeedBuilder::ItemPresentation.description_for(article).to_s).not_to include('javascript:')
      end
    end
  end

  describe '#select with post_process steps' do
    let(:item) { Nokogiri::HTML5(body).at('article:first') }

    it 'applies a single post_process step to the extracted value' do
      selectors[:title] = { selector: 'h1', post_process: { name: 'gsub', pattern: 'article', replacement: 'post' } }

      expect(instance.select(:title, item)).to eq('post1')
    end

    it 'lets a post_process step follow the href extractor' do
      selectors[:link] = {
        selector: 'a', extractor: 'href', post_process: { name: 'gsub', pattern: 'article', replacement: 'post' }
      }

      expect(instance.select(:link, item)).to eq('http://example.com/post1')
    end

    it 'applies an array of post_process steps in order' do # rubocop:disable RSpec/ExampleLength
      selectors[:title] = {
        selector: 'h1',
        post_process: [
          { name: 'gsub', pattern: 'article', replacement: 'A' },
          { name: 'gsub', pattern: '1', replacement: '9' }
        ]
      }

      expect(instance.select(:title, item)).to eq('A9')
    end

    it 'rejects an unknown post_process name when the selectors are compiled', :aggregate_failures do
      selectors[:title] = { selector: 'h1', post_process: { name: 'nope' } }

      expect { instance }
        .to raise_error(described_class::PostProcessors::UnknownPostProcessorName, "Unknown name 'nope'")
    end
  end

  describe 'the items selector' do
    it 'is not compiled as a field, so its keys are never validated as post-processors' do
      selectors[:items][:post_process] = [{ name: 'no_such_processor' }]

      expect { instance }.not_to raise_error
    end
  end

  describe '#select :url resolution' do
    subject(:value) { instance.select(:url, item) }

    let(:item) { Nokogiri::HTML5(body).at('article') }
    let(:body) { '<html><body><article><h1>T</h1><a href="/item">x</a></article></body></html>' }

    it 'prefers a configured url selector over the anchor fallback' do
      selectors[:url] = { selector: 'a', extractor: 'href' }

      expect(value.to_s).to eq('http://example.com/item')
    end

    it 'raises for a non-anchor item without a url selector' do
      expect { value }.to raise_error(described_class::InvalidSelectorName, "Selector for 'url' is not defined.")
    end

    it 'falls back to the anchor href when the url selector is explicitly nil' do
      selectors[:url] = nil
      item = Nokogiri::HTML5('<html><body><a href="/target">x</a></body></html>').at('a')

      expect(instance.select(:url, item).to_s).to eq('http://example.com/target')
    end

    it 'raises for an undefined selector that is not url, even on an anchor item' do
      anchor = Nokogiri::HTML5('<html><body><a href="/target">x</a></body></html>').at('a')

      expect { instance.select(:description, anchor) }
        .to raise_error(described_class::InvalidSelectorName, "Selector for 'description' is not defined.")
    end

    it 'raises for a configured-as-nil selector that is not url' do
      selectors[:title] = nil

      expect { instance.select(:title, item) }
        .to raise_error(described_class::InvalidSelectorName, "Selector for 'title' is not defined.")
    end
  end

  describe '#each enhancement' do
    let(:body) do
      '<html><body><article><h1>Big Title</h1><p>Some description text here.</p>' \
        '<a href="/post">Read more</a></article></body></html>'
    end

    it 'fills missing fields from the article when enhance is on', :aggregate_failures do
      selectors[:items][:enhance] = true
      article = instance.articles.first

      expect(article.title).to eq('Big Title')
      expect(article.url.to_s).to eq('http://example.com/post')
      expect(article.description).to eq('Some description text here.')
    end

    it 'leaves unselected fields empty when enhance is off', :aggregate_failures do
      selectors[:items][:enhance] = false
      selectors[:url] = { selector: 'a', extractor: 'href' }
      article = instance.articles.first

      expect(article.title).to eq('Big Title')
      expect(article.description).to be_nil
    end

    context 'with a card inside page chrome' do
      let(:body) do
        '<html><body><nav><article><h1>About us</h1><a href="/about-us">About</a></article></nav>' \
          '<main><article><h1>Big Title</h1><a href="/post">Read more</a></article></main></body></html>'
      end

      before { selectors[:items] = { selector: 'article', enhance: true } }

      it 'does not take its URL from enhance', :aggregate_failures do
        expect(instance.articles.map { _1.url.to_s }).to eq(['http://example.com/post'])
        expect(instance.admission_drops).to eq('missing_url' => 1)
      end
    end

    context 'when an explicit url selector finds no URL on a card' do
      let(:body) do
        '<html><body><main><article><h1>No link here</h1><a href="/elsewhere">x</a></article>' \
          '<article><h1>Big Title</h1><a class="r" href="/post">Read more</a></article></main></body></html>'
      end

      before do
        selectors[:items] = { selector: 'article', enhance: true }
        selectors[:url] = { selector: 'a.r', extractor: 'href' }
      end

      it 'leaves the card out instead of filling its URL', :aggregate_failures do
        expect(instance.articles.map { _1.url.to_s }).to eq(['http://example.com/post'])
        expect(instance.each_enhance_pair(linked_only: true).count).to eq(1)
      end
    end

    context 'when two items share one URL' do
      let(:body) do
        '<html><body><main><article><h1>Big Title</h1><a href="/post">Read more</a></article>' \
          '<article><h1>Big Title again</h1><a href="/post">Read more</a></article></main></body></html>'
      end

      it 'admits the first only when enhance is on', :aggregate_failures do
        selectors[:items] = { selector: 'article', enhance: true }

        expect(instance.articles.map(&:title)).to eq(['Big Title'])
      end

      it 'admits both when enhance is off', :aggregate_failures do
        selectors[:items] = { selector: 'article', enhance: false }
        selectors[:url] = { selector: 'a', extractor: 'href' }

        expect(instance.articles.size).to eq(2)
      end
    end
  end

  describe 'post_process option validation' do
    it 'rejects a post-process step that lacks a required option' do
      selectors[:title] = { selector: 'h1', post_process: { name: 'gsub' } }

      expect { instance }
        .to raise_error(described_class::PostProcessors::MissingOption, /The `pattern` option is missing/)
    end
  end

  describe 'JSON responses' do
    let(:response) do
      Html2rss::RequestService::Response.new(
        url: 'http://example.com',
        headers: { 'content-type': 'application/json' },
        body: '{"items":[{"title":"A"},{"title":"B"}]}'
      )
    end
    let(:selectors) do
      { items: { selector: 'object array object', enhance: false }, title: { selector: 'title' },
        url: { extractor: 'static', static: 'https://example.com/post' } }
    end

    it 'extracts articles from the XML view of the document' do
      expect(instance.articles.map(&:title)).to eq(%w[A B])
    end

    context 'with keys named like HTML raw-text elements' do
      let(:response) do
        Html2rss::RequestService::Response.new(
          url: 'http://example.com',
          headers: { 'content-type': 'application/json' },
          body: '{"group":[{"title":{"title":{"value":"A Paper"}},"path":"/x/1"}]}'
        )
      end
      let(:selectors) do
        { items: { selector: 'group > array > object', enhance: false },
          title: { selector: 'title title value' },
          url: { selector: '> path', extractor: 'text', post_process: { name: 'template', string: 'https://example.com%<self>s' } } }
      end

      it 'selects nested title keys and a direct-child path', :aggregate_failures do
        article = instance.articles.first
        expect(article.title).to eq('A Paper')
        expect(article.url.to_s).to eq('https://example.com/x/1')
      end
    end

    context 'with camelCase key names' do
      let(:response) do
        Html2rss::RequestService::Response.new(
          url: 'http://example.com',
          headers: { 'content-type': 'application/json' },
          body: '{"rows":[{"workSummary":"W"}]}'
        )
      end
      let(:selectors) do
        { items: { selector: 'rows > array > object', enhance: false },
          title: { selector: 'worksummary' },
          url: { extractor: 'static', static: 'https://example.com/post' } }
      end

      it 'selects the key lowercase' do
        expect(instance.articles.map(&:title)).to eq(%w[W])
      end
    end

    context 'with non-XML key names' do
      let(:response) do
        Html2rss::RequestService::Response.new(
          url: 'http://example.com',
          headers: { 'content-type': 'application/json' },
          body: '{"rows":[{"@id":{"title":"AT"},"0":{"title":"ZT"}}]}'
        )
      end
      let(:selectors) do
        { items: { selector: 'rows > array > object > object', enhance: false },
          title: { selector: 'title' },
          url: { extractor: 'static', static: 'https://example.com/post' } }
      end

      it 'keeps the children of @id and 0 reachable' do
        expect(instance.articles.map(&:title)).to eq(%w[AT ZT])
      end
    end

    context 'with a top-level root key' do
      let(:response) do
        Html2rss::RequestService::Response.new(
          url: 'http://example.com',
          headers: { 'content-type': 'application/json' },
          body: '{"root":[{"title":"R"}]}'
        )
      end
      let(:selectors) do
        { items: { selector: 'root > array > object', enhance: false },
          title: { selector: 'title' },
          url: { extractor: 'static', static: 'https://example.com/post' } }
      end

      it 'selects it without the document wrapper interfering' do
        expect(instance.articles.map(&:title)).to eq(%w[R])
      end
    end
  end

  describe '#select reserved names' do
    it 'rejects the items key as an attribute selector' do
      expect { instance.select(:items, Nokogiri::HTML5(body).at('article')) }
        .to raise_error(described_class::InvalidSelectorName, "Attribute selector 'items' is reserved for items.")
    end
  end

  describe 'document base URL' do
    let(:response) do
      Html2rss::RequestService::Response.new(
        url: Html2rss::Url.from_absolute('https://example.com/en/list/'),
        headers: { 'content-type': 'text/html' }, body:
      )
    end
    let(:selectors) do
      {
        items: { selector: 'article', enhance: false },
        title: { selector: 'h1' },
        url: { selector: 'a', extractor: 'href' },
        enclosure: { selector: 'a.file', extractor: 'href', content_type: 'application/pdf' }
      }
    end
    let(:body) do
      <<~HTML
        <html><head>#{base}</head><body>
          <article><h1>one</h1><a class="file" href="files/a.pdf">PDF</a></article>
        </body></html>
      HTML
    end

    context 'when the page declares <base href="/">' do
      let(:base) { '<base href="/">' }

      it 'resolves the href extractor and the enclosure against it', :aggregate_failures do
        expect(instance.articles.first.url.to_s).to eq('https://example.com/files/a.pdf')
        expect(instance.articles.first.enclosures.map { _1.url.to_s }).to eq(['https://example.com/files/a.pdf'])
      end
    end

    context 'when the page declares no usable base' do
      let(:base) { '<base href="javascript:void(0)">' }

      it 'resolves against the page URL' do
        expect(instance.articles.first.url.to_s).to eq('https://example.com/en/list/files/a.pdf')
      end
    end
  end
end
