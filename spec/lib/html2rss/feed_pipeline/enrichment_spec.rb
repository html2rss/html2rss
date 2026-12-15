# frozen_string_literal: true

require 'spec_helper'

# rubocop:disable-next RSpec/ExampleLength -- stubbed HTTP setup
RSpec.describe Html2rss::FeedPipeline::Enrichment do
  let(:full_html) { File.read('spec/fixtures/enrichment/article_full.html') }
  let(:meta_html) { File.read('spec/fixtures/enrichment/article_meta.html') }
  let(:policy) { Html2rss::RequestService::Policy.new(max_requests: 1) }
  let(:session) do
    context = Html2rss::RequestService::Context.new(
      url: 'https://example.com/news', policy:,
      budget: Html2rss::RequestService::Budget.new(max_requests: 1, total_timeout_seconds: 60)
    )
    Html2rss::RequestSession.new(context:, strategy: :default)
  end

  def article(path, **fields)
    Html2rss::Article.new(url: "https://example.com/#{path}", title: path, id: path, **fields)
  end

  def stub_page(path, body, status: 200)
    stub_request(:get, "https://example.com/#{path}")
      .to_return(status:, body:, headers: { 'Content-Type' => 'text/html' })
  end

  describe '.call' do
    let(:published_at_for) do
      lambda do |path, html|
        stub_page(path, html)
        described_class.call([article(path)], request_session: session).articles.first.published_at
      end
    end

    it 'fills only the missing fields from JSON-LD and keeps listing values', :aggregate_failures do
      stub_page('a', full_html)
      listed = article('a', author: 'Listing Author', description: 'Listing description')
      result = described_class.call([listed], request_session: session)
      filled = result.articles.first

      expect(filled.author).to eq('Listing Author')
      expect(filled.published_at.iso8601).to eq('2024-05-06T07:08:09+00:00')
      expect(filled.image.to_s).to eq('https://example.com/img/page.jpg')
      expect(filled.description).to eq('Listing description')
      expect(filled.title).to eq('a')
      expect(result.tally).to eq(enriched: 1)
    end

    def ld_page(*objects)
      scripts = objects.map { %(<script type="application/ld+json">#{JSON.generate(_1)}</script>) }
      "<!doctype html><html><head>#{scripts.join}</head><body></body></html>"
    end

    it 'takes author only from the Thing author and the date only from datePublished', :aggregate_failures do
      weak = { '@type' => 'NewsArticle', headline: 'H', publisher: { '@type' => 'Organization', name: 'Pub' },
               dateModified: '2024-09-09', uploadDate: '2024-08-08', dateCreated: '2024-07-07' }
      stub_page('s', ld_page(weak))
      filled = described_class.call([article('s')], request_session: session).articles.first

      expect(filled.author).to be_nil
      expect(filled.published_at).to be_nil
    end

    it 'prefers the Thing matching the page url over a related article listed first', :aggregate_failures do
      related = { '@type' => 'NewsArticle', url: 'https://example.com/other', author: { name: 'Related' },
                  datePublished: '2020-01-01' }
      own = { '@type' => 'NewsArticle', url: 'https://example.com/p', author: { name: 'Own' },
              datePublished: '2024-01-01' }
      stub_page('p', ld_page(related, own))
      filled = described_class.call([article('p')], request_session: session).articles.first

      expect(filled.author).to eq('Own')
      expect(filled.published_at.year).to eq(2024)
    end

    it 'prefers an article-typed Thing over another type when no url matches', :aggregate_failures do
      other = { '@type' => 'TechArticle', name: 'R', author: { name: 'Cook' } }
      news = { '@type' => 'BlogPosting', headline: 'B', author: { name: 'Blogger' } }
      stub_page('q', ld_page(other, news))

      expect(described_class.call([article('q')], request_session: session).articles.first.author).to eq('Blogger')
    end

    it 'keeps document order when nothing matches or is article-typed' do
      first = { '@type' => 'TechArticle', name: 'A', author: { name: 'First' } }
      second = { '@type' => 'TechArticle', name: 'B', author: { name: 'Second' } }
      stub_page('r', ld_page(first, second))

      expect(described_class.call([article('r')], request_session: session).articles.first.author).to eq('First')
    end

    it 'falls back to meta tags and resolves a relative image', :aggregate_failures do
      stub_page('m', meta_html)
      filled = described_class.call([article('m')], request_session: session).articles.first

      expect(filled.author).to eq('Meta Author')
      expect(filled.image.to_s).to eq('https://example.com/img/og.jpg')
      expect(filled.published_at.iso8601).to eq('2024-03-02T10:00:00+00:00')
    end

    it 'never takes a modified meta as published, but takes the published one beside it', :aggregate_failures do
      modified = '<meta property="article:modified_time" content="2024-09-09">' \
                 '<meta name="lastmod" content="2024-09-09">'
      published = '<meta name="DC.date" content="2024-02-02">'

      expect(published_at_for.call('mo', modified)).to be_nil
      expect(published_at_for.call('mp', modified + published).to_date).to eq(Date.new(2024, 2, 2))
    end

    it 'skips an implausible JSON-LD date for the published meta' do
      html = ld_page({ '@type' => 'NewsArticle', headline: 'H', datePublished: '1970-01-01T00:00:00Z' })
             .sub('</head>', '<meta name="parsely-pub-date" content="2024-03-03T10:00:00Z"></head>')

      expect(published_at_for.call('lj', html).iso8601).to eq('2024-03-03T10:00:00+00:00')
    end

    it 'reads a meta epoch and body markup dates', :aggregate_failures do
      expect(published_at_for.call('ep', '<meta name="timestamp" content="1700000000">').iso8601)
        .to eq('2023-11-14T22:13:20+00:00')
      expect(published_at_for.call('ip', '<span itemprop="datePublished">May 4, 2024</span>').to_date)
        .to eq(Date.new(2024, 5, 4))
      expect(published_at_for.call('tp', '<time pubdate datetime="2024-05-05">x</time>').to_date)
        .to eq(Date.new(2024, 5, 5))
      expect(published_at_for.call('ed', '<p class="entry-date">6 May 2024</p>').to_date).to eq(Date.new(2024, 5, 6))
    end

    it 'rejects a page date next month for the next plausible candidate' do
      allow(Html2rss::Article::PublishedAt).to receive(:utc_today).and_return(Date.new(2026, 11, 20))
      html = ld_page({ '@type' => 'NewsArticle', headline: 'H', datePublished: '2026-12-20T10:00:00Z' })
             .sub('</head>', '<meta name="date" content="2026-11-21">' \
                             '<meta name="parsely-pub-date" content="2026-12-21T10:00:00Z"></head>')

      expect(published_at_for.call('nm', html).to_date).to eq(Date.new(2026, 11, 21))
    end

    it 'leaves the date empty when every candidate is implausible' do
      html = '<meta name="date" content="2999-01-01"><i class="entry-date">$5</i>'

      expect(published_at_for.call('fu', html)).to be_nil
    end

    it 'does not fetch an article that already has every field', :aggregate_failures do
      complete = article('c', author: 'A', image: 'https://example.com/i.jpg', published_at: '2020-01-01')
      result = described_class.call([complete], request_session: session)

      expect(result.articles).to eq([complete])
      expect(WebMock).not_to have_requested(:get, 'https://example.com/c')
    end

    it 'honours the cap and leaves later items unfetched', :aggregate_failures do
      stub_page('x1', full_html)
      stub_page('x2', full_html)
      result = described_class.call([article('x1'), article('x2'), article('x3')], request_session: session,
                                                                                   max_fetches: 2)

      expect(result.tally).to eq(enriched: 2)
      expect(result.articles.last.author).to be_nil
      expect(WebMock).not_to have_requested(:get, 'https://example.com/x3')
    end

    it 'clamps max_fetches to the hard maximum' do
      (1..12).each { stub_page("h#{_1}", full_html) }
      described_class.call((1..12).map { article("h#{_1}") }, request_session: session, max_fetches: 99)

      expect(WebMock).to have_requested(:get, %r{example\.com/h\d+}).times(described_class::MAX_FETCHES)
    end

    it 'counts a failed fetch, keeps the item and continues', :aggregate_failures do
      stub_page('bad', 'denied', status: 403)
      stub_page('ok', full_html)
      bad = article('bad')
      result = described_class.call([bad, article('ok')], request_session: session)

      expect(result.articles.first).to equal(bad)
      expect(result.tally).to eq(enriched: 1, enrich_failed: 1)
    end

    it 'counts a non-html response as failed' do
      stub_request(:get, 'https://example.com/j')
        .to_return(body: '{}', headers: { 'Content-Type' => 'application/json' })
      result = described_class.call([article('j')], request_session: session)

      expect(result.tally).to eq(enrich_failed: 1)
    end

    it 'counts an off-origin article as failed and cross-origin skipped without a request', :aggregate_failures do
      off = Html2rss::Article.new(url: 'https://other.example.org/p', title: 't', id: 'p')
      result = described_class.call([off], request_session: session)

      expect(result.tally).to eq(enrich_failed: 1, enrich_skipped_cross_origin: 1)
      expect(WebMock).not_to have_requested(:get, 'https://other.example.org/p')
    end

    it 'never exceeds the listing budget plus max_fetches in total requests' do
      (1..5).each { stub_page("t#{_1}", full_html) }
      stub_request(:get, 'https://example.com/news')
        .to_return(body: '<html></html>', headers: { 'Content-Type' => 'text/html' })
      session.fetch_initial_response
      described_class.call((1..5).map { article("t#{_1}") }, request_session: session, max_fetches: 3)

      expect(WebMock).to have_requested(:get, %r{example\.com/}).times(policy.max_requests + 3)
    end
  end

  it 'bounds a build at the policy ceiling plus the enrichment allowance' do
    expect(described_class::MAX_TOTAL_REQUESTS).to eq(Html2rss::RequestService::Policy::MAX_REQUESTS_CEILING + 10)
  end
end
