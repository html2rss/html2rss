# frozen_string_literal: true

# rubocop:disable RSpec/ExampleLength

require 'spec_helper'

RSpec.describe Html2rss::Syndication::Discovery do
  describe '.page_dir_paths' do
    it 'returns directory-relative feed guesses for nested pages' do
      expect(described_class.page_dir_paths('https://example.com/news/index.html')).to eq(
        %w[/news/feed /news/rss.xml /news/atom.xml]
      )
    end

    it 'returns no directory guesses for the origin root' do
      expect(described_class.page_dir_paths('https://example.com/')).to eq([])
    end

    it 'returns no directory guesses for a bare origin without a trailing slash' do
      expect(described_class.page_dir_paths('https://example.com')).to eq([])
    end

    it 'uses the root directory for top-level pages', :aggregate_failures do
      expect(described_class.page_dir_paths('https://example.com/index.html')).to eq(
        %w[/feed /rss.xml /atom.xml]
      )
      expect(described_class.page_dir_paths('https://example.com/index.html?page=2')).to eq(
        %w[/feed /rss.xml /atom.xml]
      )
    end
  end

  describe '.candidate_urls' do
    it 'prefers head alternate links from a parsed document before path guesses', :aggregate_failures do
      doc = Nokogiri::HTML5(<<~HTML)
        <html><head>
          <link rel="alternate" type="application/rss+xml" href="/custom.xml">
        </head></html>
      HTML

      urls = described_class.candidate_urls(
        page_url: 'https://example.com/blog/',
        parsed_body: doc
      )

      expect(urls.first.to_s).to eq('https://example.com/custom.xml')
      expect(urls.map(&:to_s)).to include('https://example.com/feed')
    end

    it 'prefers an alternate whose title or URL hints audio on a podcast page', :aggregate_failures do
      doc = Nokogiri::HTML5(<<~HTML)
        <html><head>
          <title>Example Show Podcast</title>
          <link rel="alternate" type="application/rss+xml" title="Example &raquo; Feed" href="/feed/">
          <link rel="alternate" type="application/rss+xml" title="Example &raquo; Comments" href="/comments/feed/">
          <link rel="alternate" type="application/rss+xml" title="Show (MP3 Audio)" href="/feed/a/">
          <link rel="alternate" type="application/rss+xml" title="Show" href="/feed/m4a/">
        </head></html>
      HTML

      urls = described_class.candidate_urls(page_url: 'https://example.com/', parsed_body: doc).map(&:to_s)

      expect(urls.first(3)).to eq(%w[https://example.com/feed/a/ https://example.com/feed/m4a/
                                     https://example.com/feed/])
      expect(urls).not_to include('https://example.com/comments/feed/')
    end

    it 'ranks the podcast alternate after the guesses on a news page', :aggregate_failures do
      doc = Nokogiri::HTML5(<<~HTML)
        <html><head>
          <title>Example Daily: local news</title>
          <meta property="og:type" content="website">
          <link rel="alternate" type="application/rss+xml" title="News" href="/news.xml">
          <link rel="alternate" type="application/rss+xml" title="Morning Podcast" href="/podcast.xml">
          <script type="application/ld+json">{"@type": "NewsArticle", "audio": {"name": "AudioObject"}}</script>
        </head></html>
      HTML

      urls = described_class.candidate_urls(page_url: 'https://example.com/news/', parsed_body: doc).map(&:to_s)

      expect(urls.first(2)).to eq(%w[https://example.com/news.xml https://example.com/news/feed])
      expect(urls.last).to eq('https://example.com/podcast.xml')
    end

    context 'with a mix of audio-hinted alternates, other alternates and path guesses' do
      let(:alternates) do
        <<~HTML
          <link rel="alternate" type="application/rss+xml" title="Tide Talk podcast" href="https://feeds.example.net/tide-talk/rss">
          <link rel="alternate" type="application/rss+xml" title="Example Daily news" href="https://example.com/feed.xml">
          <link rel="alternate" type="application/rss+xml" title="Show" href="/feed/mp3/">
          <link rel="alternate" type="application/rss+xml" title="Events" href="/events.xml">
        HTML
      end
      let(:guesses) do
        described_class.candidate_urls(page_url: 'https://example.com/', parsed_body: Nokogiri::HTML5('')).map(&:to_s)
      end
      let(:podcast_urls) { %w[https://feeds.example.net/tide-talk/rss https://example.com/feed/mp3/] }
      let(:other_urls) { %w[https://example.com/feed.xml https://example.com/events.xml] }

      def ranked(title)
        doc = Nokogiri::HTML5("<html><head><title>#{title}</title>#{alternates}</head></html>")
        described_class.candidate_urls(page_url: 'https://example.com/', parsed_body: doc).map(&:to_s)
      end

      it 'ranks audio-hinted alternates after the path guesses on a page without podcast signals' do
        expect(ranked('Example Daily: local news')).to eq((other_urls + guesses + podcast_urls).uniq)
      end

      it 'ranks audio-hinted alternates first, then other alternates, then guesses on a podcast page' do
        expect(ranked('Example Podcast')).to eq((podcast_urls + other_urls + guesses).uniq)
      end
    end

    {
      'its URL path' => ['https://example.com/episodes/42', ''],
      'its title' => ['https://example.com/', '<title>Example AUDIO Archive</title>'],
      'an og:type of music.*' => ['https://example.com/', '<meta property="og:type" content=" Music.Song">'],
      'an og:type of video.*' => ['https://example.com/', '<meta property="og:type" content="video.episode">'],
      'a Schema PodcastSeries' =>
        ['https://example.com/', '<script type="application/ld+json">{"@type": "PodcastSeries"}</script>'],
      'a nested Schema PodcastEpisode URL type' =>
        ['https://example.com/', '<script type="application/ld+json">{"@graph": [{"@type" : ' \
                                 '["WebPage", "https://schema.org/PodcastEpisode"]}]}</script>'],
      'a Schema AudioObject' =>
        ['https://example.com/', '<script type="application/ld+json">{"@type":"audioobject"}</script>']
    }.each do |signal, (page_url, head)|
      it "prefers the audio-hinted alternate on a podcast page shown by #{signal}" do
        doc = Nokogiri::HTML5(<<~HTML)
          <html><head>#{head}
            <link rel="alternate" type="application/rss+xml" title="News" href="/news.xml">
            <link rel="alternate" type="application/rss+xml" title="Show" href="/feed/mp3/">
          </head></html>
        HTML

        urls = described_class.candidate_urls(page_url:, parsed_body: doc).map(&:to_s)

        expect(urls.first(2)).to eq(%w[https://example.com/feed/mp3/ https://example.com/news.xml])
      end
    end

    it 'keeps the alternates ahead of the guesses on a page whose host carries a podcast word' do
      doc = Nokogiri::HTML5(<<~HTML)
        <html><head>
          <link rel="alternate" type="application/rss+xml" title="News" href="/news.xml">
          <link rel="alternate" type="application/rss+xml" title="Show" href="/feed/mp3/">
        </head></html>
      HTML

      urls = described_class.candidate_urls(page_url: 'https://show-podcast.example.com/', parsed_body: doc).map(&:to_s)

      expect(urls.first(2)).to eq(%w[https://show-podcast.example.com/news.xml https://show-podcast.example.com/feed/mp3/])
    end

    it 'ignores podcast words outside the page path and non-media og:types', :aggregate_failures do
      doc = Nokogiri::HTML5(<<~HTML)
        <html><head>
          <meta property="og:type" content="article.music">
          <script type="text/plain">{"@type": "PodcastSeries"}</script>
          <link rel="alternate" type="application/rss+xml" title="News" href="/news.xml">
          <link rel="alternate" type="application/rss+xml" title="Podcast" href="/podcast.xml">
        </head></html>
      HTML

      urls = described_class.candidate_urls(page_url: 'https://example.com/news?type=podcast', parsed_body: doc)

      expect(urls.first.to_s).to eq('https://example.com/news.xml')
    end

    it 'matches podcast page hints word-ish and case-insensitively', :aggregate_failures do
      hinted = ['Podcasts', '/episode-12/', 'Example AUDIO']
      unhinted = ['Audiobooks', 'Podcasting tips', '/mp3/', 'News']

      expect(hinted.grep(described_class::PODCAST_PAGE_HINT)).to eq(hinted)
      expect(unhinted.grep(described_class::PODCAST_PAGE_HINT)).to be_empty
    end

    it 'matches the unambiguous podcast words of other languages, and leaves general words alone',
       :aggregate_failures do
      hinted = ['Épisode 4', '/episodios/', 'ÉPISODES', 'Episódio 2', 'ポッドキャスト一覧', '音声エピソード']
      unhinted = ['Folge 3', 'Avsnitt', 'Odcinek', 'Aflevering', 'Episodically']

      [described_class::PODCAST_PAGE_HINT, described_class::AUDIO_HINT].each do |hint|
        expect(hinted.grep(hint)).to eq(hinted)
        expect(unhinted.grep(hint)).to be_empty
      end
    end

    it 'matches audio hints word-ish and case-insensitively', :aggregate_failures do
      hinted = ['Podcast Feed', 'EPISODES', 'Audio', '/feed/opus/', '/podcast09/x.xml', '/aac.xml', '/podcasts/']
      unhinted = ['Audiobooks', 'Podcasting tips', '/feed/mp3x', 'aacounty', 'News feed']

      expect(hinted.grep(described_class::AUDIO_HINT)).to eq(hinted)
      expect(unhinted.grep(described_class::AUDIO_HINT)).to be_empty
    end

    it 'reads head alternates from any HTML document subclass' do
      doc = Nokogiri::HTML5('<head><link rel="alternate" type="application/rss+xml" href="/h5.xml"></head>')

      urls = described_class.candidate_urls(page_url: 'https://example.com/', parsed_body: doc)

      expect(urls.first.to_s).to eq('https://example.com/h5.xml')
    end

    it 'keeps document order when no alternate hints audio' do
      doc = Nokogiri::HTML5(<<~HTML)
        <html><head>
          <link rel="alternate" type="application/rss+xml" title="News" href="/news.xml">
          <link rel="alternate" type="application/atom+xml" title="Events" href="/events.xml">
        </head></html>
      HTML

      urls = described_class.candidate_urls(page_url: 'https://example.com/', parsed_body: doc).map(&:to_s)

      expect(urls.first(2)).to eq(%w[https://example.com/news.xml https://example.com/events.xml])
    end

    it 'falls back to string HTML alternate scanning when no document is given' do
      html = '<link rel="alternate" type="application/atom+xml" href="/atom.xml">'
      urls = described_class.candidate_urls(page_url: 'https://example.com/', html:)

      expect(urls.first.to_s).to eq('https://example.com/atom.xml')
    end

    it 'orders alternates, directory guesses, catalog paths, then extra paths', :aggregate_failures do
      html = '<link rel="alternate" type="application/rss+xml" href="/feed">'

      urls = described_class.candidate_urls(
        page_url: 'https://example.com/news/index.html', html:, extra_paths: ['/extra', '/feed']
      )

      expect(urls.map(&:to_s)).to eq(%w[
                                       https://example.com/feed
                                       https://example.com/news/feed
                                       https://example.com/news/rss.xml
                                       https://example.com/news/atom.xml
                                       https://example.com/feed.xml
                                       https://example.com/rss
                                       https://example.com/rss.xml
                                       https://example.com/atom.xml
                                       https://example.com/index.xml
                                       https://example.com/news/rss
                                       https://example.com/blog/feed
                                       https://example.com/blog/rss.xml
                                       https://example.com/extra
                                     ])
    end

    it 'works without html or a parsed body and ignores a non-document parsed body', :aggregate_failures do
      expect(described_class.candidate_urls(page_url: 'https://example.com/')).to include(
        Html2rss::Url.from_absolute('https://example.com/feed')
      )

      html = '<link rel="alternate" type="application/atom+xml" href="/atom-alt.xml">'
      urls = described_class.candidate_urls(page_url: 'https://example.com/', parsed_body: 'not a document', html:)

      expect(urls.first.to_s).to eq('https://example.com/atom-alt.xml')
    end

    it 'drops hrefs and extra paths that cannot be resolved to a URL', :aggregate_failures do
      html = '<link rel="alternate" type="application/rss+xml" href="http://exa mple.com/x">'

      urls = nil
      expect do
        urls = described_class.candidate_urls(
          page_url: 'https://example.com/', html:, extra_paths: ['ht tp://x', '/kept']
        )
      end.not_to raise_error
      expect(urls).to all(be_a(Html2rss::Url))
      expect(urls.map(&:to_s)).to include('https://example.com/kept')
      expect(urls.map(&:to_s)).not_to include(a_string_including('exa mple'), a_string_including('ht tp'))
    end

    it 'falls back to string HTML alternates when the parsed document has none' do
      doc = Nokogiri::HTML5('<html><head></head><body>no feeds</body></html>')
      html = '<link rel="alternate" type="application/rss+xml" href="/from-html.xml">'

      urls = described_class.candidate_urls(page_url: 'https://example.com/', parsed_body: doc, html:)

      expect(urls.first.to_s).to eq('https://example.com/from-html.xml')
    end
  end

  describe '.feedish?' do
    it 'accepts RSS content types' do
      expect(described_class.feedish?(feed_response(body: '<rss', content_type: 'application/rss+xml'))).to be true
    end

    it 'trusts text/plain: a feed body under it is not feedish' do
      expect(
        described_class.feedish?(
          feed_response(body: '<?xml version="1.0"?><rss version="2.0">', content_type: 'text/plain')
        )
      ).to be false
    end

    it 'rejects non-success status' do
      expect(
        described_class.feedish?(feed_response(body: '<rss', content_type: 'application/rss+xml', status: 404))
      ).to be false
    end

    it 'accepts only 2xx statuses, and nil when a body is present', :aggregate_failures do
      { 199 => false, 200 => true, 299 => true, 300 => false }.each do |status, expected|
        response = feed_response(body: '<rss', content_type: 'application/rss+xml', status:)
        expect(described_class.feedish?(response)).to be(expected), "status #{status}"
      end
      expect(described_class.feedish?(feed_response(body: '<rss', content_type: 'application/rss+xml', status: nil)))
        .to be true
    end

    it 'rejects a missing response and a non-feed body', :aggregate_failures do
      expect(described_class.feedish?(nil)).to be false
      expect(described_class.feedish?(feed_response(body: '<html>', content_type: 'text/html'))).to be false
    end
  end

  describe '.native_feed_url' do
    let(:page_url) { Html2rss::Url.from_absolute('https://example.com/news/') }
    let(:session) { instance_double(Html2rss::RequestSession) }
    let(:hit) do
      feed_response(body: '<rss version="2.0"></rss>', content_type: 'application/rss+xml',
                    url: 'https://feeds.example.net/show.xml')
    end
    let(:page) do
      feed_response(
        body: '<head><link rel="alternate" type="application/rss+xml" href="https://feeds.example.net/show.xml"></head>',
        content_type: 'text/html', url: page_url.to_s
      )
    end

    it 'follows the fetched page\'s advertised feed on another host first', :aggregate_failures do
      allow(session).to receive(:follow_up).and_return(hit)

      expect(described_class.native_feed_url(response: page, request_session: session).to_s)
        .to eq('https://feeds.example.net/show.xml')
      expect(session).to have_received(:follow_up).once.with(
        url: Html2rss::Url.from_absolute('https://feeds.example.net/show.xml'), relation: :advertised_feed,
        origin_url: page_url, advertisement: kind_of(Html2rss::RequestService::FeedAdvertisement)
      )
    end

    it 'reads a non-HTML page as raw alternates without parsing it' do
      body = '<link rel="alternate" type="application/rss+xml" href="/alt.xml">'
      plain = feed_response(body:, content_type: 'text/plain', url: page_url.to_s)
      allow(session).to receive(:follow_up).and_return(hit)

      described_class.native_feed_url(response: plain, request_session: session)

      expect(session).to have_received(:follow_up).once.with(
        url: Html2rss::Url.from_absolute('https://example.com/alt.xml'), relation: :auto_source, origin_url: page_url
      )
    end

    it 'resolves a relative alternate against the page a redirect landed on', :aggregate_failures do
      body = '<head><link rel="alternate" type="application/rss+xml" href="feed.xml"></head>'
      landed = feed_response(body:, content_type: 'text/html', url: 'https://www.example.com/blog/')
      allow(session).to receive(:follow_up).and_return(hit)

      described_class.native_feed_url(response: landed, request_session: session)

      expect(session).to have_received(:follow_up).once.with(
        url: Html2rss::Url.from_absolute('https://www.example.com/blog/feed.xml'), relation: :advertised_feed,
        origin_url: Html2rss::Url.from_absolute('https://www.example.com/blog/'),
        advertisement: kind_of(Html2rss::RequestService::FeedAdvertisement)
      )
    end
  end

  describe '.best_feed_url' do
    let(:page_url) { Html2rss::Url.from_absolute('https://example.com/news/') }
    let(:session) { instance_double(Html2rss::RequestSession) }
    let(:miss) { feed_response(body: 'not a feed', content_type: 'text/html') }
    let(:hit) do
      feed_response(body: '<rss version="2.0"></rss>', content_type: 'application/rss+xml',
                    url: 'https://example.com/news/atom.xml')
    end

    it 'stops at the first feedish candidate without probing further', :aggregate_failures do
      feed_response = Html2rss::RequestService::Response.new(
        body: '<?xml version="1.0"?><rss version="2.0"><channel></channel></rss>',
        headers: { 'content-type' => 'application/rss+xml' },
        url: Html2rss::Url.from_absolute('https://example.com/news/feed'),
        status: 200
      )

      allow(session).to receive(:follow_up).and_return(feed_response)

      selected = described_class.best_feed_url(
        page_url:,
        request_session: session,
        html: ''
      )

      expect(selected.to_s).to eq('https://example.com/news/feed')
      expect(session).to have_received(:follow_up).once
    end

    it 'skips probe errors and continues to the next candidate' do
      miss = Html2rss::RequestService::Response.new(
        body: 'not a feed',
        headers: { 'content-type' => 'text/html' },
        url: Html2rss::Url.from_absolute('https://example.com/news/rss.xml'),
        status: 200
      )
      hit = Html2rss::RequestService::Response.new(
        body: '<rss version="2.0"></rss>',
        headers: { 'content-type' => 'application/rss+xml' },
        url: Html2rss::Url.from_absolute('https://example.com/news/atom.xml'),
        status: 200
      )

      allow(session).to receive(:follow_up).and_invoke(
        ->(**) { raise Html2rss::RequestService::CrossOriginFollowUpDenied, 'denied' },
        ->(**) { miss },
        ->(**) { hit }
      )

      selected = described_class.best_feed_url(page_url:, request_session: session, html: '')

      # Candidates: /news/feed (error), /news/rss.xml (miss), /news/atom.xml (hit)
      expect(selected.to_s).to eq('https://example.com/news/atom.xml')
    end

    it 'propagates contract errors raised while probing a candidate' do
      allow(session).to receive(:follow_up).and_raise(Html2rss::RequestService::Context::InvalidError)

      expect { described_class.best_feed_url(page_url:, request_session: session, html: '') }
        .to raise_error(Html2rss::ContractError)
    end

    it 'caps candidate probes at max_probes when no feed is found', :aggregate_failures do
      miss = Html2rss::RequestService::Response.new(
        body: 'not a feed',
        headers: { 'content-type' => 'text/html' },
        url: Html2rss::Url.from_absolute('https://example.com/news/feed'),
        status: 200
      )
      allow(session).to receive(:follow_up).and_return(miss)

      selected = described_class.best_feed_url(
        page_url:,
        request_session: session,
        html: '',
        max_probes: 1
      )

      expect(selected).to be_nil
      expect(session).to have_received(:follow_up).once
    end

    it 'probes past misses when uncapped and finds a later feed', :aggregate_failures do
      allow(session).to receive(:follow_up).and_invoke(->(**) { miss }, ->(**) { miss }, ->(**) { hit })

      selected = described_class.best_feed_url(page_url:, request_session: session, html: '', max_probes: nil)

      expect(selected.to_s).to eq('https://example.com/news/atom.xml')
      expect(session).to have_received(:follow_up).exactly(3).times
    end

    it 'finds a feed within max_probes when it is the last allowed candidate' do
      allow(session).to receive(:follow_up).and_invoke(->(**) { miss }, ->(**) { hit })

      selected = described_class.best_feed_url(page_url:, request_session: session, html: '', max_probes: 2)

      expect(selected.to_s).to eq('https://example.com/news/atom.xml')
    end

    it 'probes candidates as same-origin auto-source follow-ups from the page origin', :aggregate_failures do
      allow(session).to receive(:follow_up).and_return(miss)

      described_class.best_feed_url(page_url:, request_session: session, html: '', max_probes: 1)

      expect(session).to have_received(:follow_up).with(
        url: having_attributes(to_s: 'https://example.com/news/feed'),
        relation: :auto_source,
        origin_url: having_attributes(host: 'example.com')
      )
    end

    it 'considers HTML string alternates before path guesses' do
      allow(session).to receive(:follow_up).and_return(hit)
      html = '<link rel="alternate" type="application/rss+xml" href="/alt.xml">'

      described_class.best_feed_url(page_url:, request_session: session, html:)

      expect(session).to have_received(:follow_up).with(
        url: having_attributes(to_s: 'https://example.com/alt.xml'), relation: :auto_source,
        origin_url: having_attributes(host: 'example.com')
      )
    end

    it 'fetches parsed-document alternates first, as advertised feeds carrying the page proof' do
      allow(session).to receive(:follow_up).and_return(hit)
      doc = Nokogiri::HTML5('<head><link rel="alternate" type="application/rss+xml" href="/doc.xml"></head>')

      described_class.best_feed_url(page_url:, request_session: session, parsed_body: doc)

      expect(session).to have_received(:follow_up).with(
        url: having_attributes(to_s: 'https://example.com/doc.xml'), relation: :advertised_feed,
        origin_url: page_url,
        advertisement: having_attributes(
          page_url:, feeds: { Html2rss::Url.from_absolute('https://example.com/doc.xml') => '' }
        )
      )
    end

    it 'fetches an advertised feed on another host as an advertised feed of the page' do
      allow(session).to receive(:follow_up).and_return(hit)
      doc = Nokogiri::HTML5(
        '<head><link rel="alternate" type="application/rss+xml" href="https://feeds.example.net/show.xml"></head>'
      )

      described_class.best_feed_url(page_url:, request_session: session, parsed_body: doc, max_probes: 1)

      expect(session).to have_received(:follow_up).once.with(
        url: Html2rss::Url.from_absolute('https://feeds.example.net/show.xml'), relation: :advertised_feed,
        origin_url: page_url, advertisement: kind_of(Html2rss::RequestService::FeedAdvertisement)
      )
    end

    it 'fetches an advertised http feed on another host as https only', :aggregate_failures do
      allow(session).to receive(:follow_up).and_raise(Html2rss::RequestService::ConnectionFailed, 'refused')
      doc = Nokogiri::HTML5(
        '<head><link rel="alternate" type="application/rss+xml" href="http://feeds.example.net/show.xml"></head>'
      )

      selected = described_class.best_feed_url(page_url:, request_session: session, parsed_body: doc, max_probes: 1)

      expect(selected).to be_nil
      expect(session).to have_received(:follow_up).once
      expect(session).to have_received(:follow_up).with(hash_including(url: having_attributes(scheme: 'https')))
    end

    it 'probes path guesses as same-origin auto-source follow-ups even when the page advertises feeds' do
      allow(session).to receive(:follow_up).and_invoke(->(**) { miss }, ->(**) { miss })
      doc = Nokogiri::HTML5('<head><link rel="alternate" type="application/rss+xml" href="/doc.xml"></head>')

      described_class.best_feed_url(page_url:, request_session: session, parsed_body: doc, max_probes: 2)

      expect(session).to have_received(:follow_up).with(
        url: having_attributes(to_s: 'https://example.com/news/feed'), relation: :auto_source, origin_url: page_url
      )
    end

    it 'probes caller-supplied extra paths' do
      allow(session).to receive(:follow_up).and_return(miss)

      described_class.best_feed_url(page_url:, request_session: session, html: '', extra_paths: ['/news/custom-feed'])

      expect(session).to have_received(:follow_up).with(
        url: having_attributes(to_s: 'https://example.com/news/custom-feed'), relation: :auto_source,
        origin_url: having_attributes(host: 'example.com')
      )
    end

    it 'returns the validated response itself, not only its URL' do
      allow(session).to receive(:follow_up).and_return(hit)

      response = described_class.best_feed_response(page_url:, request_session: session, html: '')

      expect(response).to be(hit)
    end

    it 'returns nil and logs no selection when no candidate is a feed', :aggregate_failures do
      allow(session).to receive(:follow_up).and_return(miss)
      allow(Html2rss::Log).to receive(:info)

      expect(described_class.best_feed_response(page_url:, request_session: session, html: '')).to be_nil
      expect(Html2rss::Log).not_to have_received(:info)
    end

    it 'logs the candidate count before probing', :aggregate_failures do
      allow(session).to receive(:follow_up).and_return(miss)
      allow(Html2rss::Log).to receive(:debug)

      described_class.best_feed_response(page_url:, request_session: session, html: '', extra_paths: ['/x'])

      expect(Html2rss::Log).to have_received(:debug).with(
        'Syndication::Discovery: host=example.com candidate_count=13'
      )
    end

    it 'logs a debug line and continues when a probe is refused' do
      allow(session).to receive(:follow_up).and_invoke(
        ->(**) { raise Html2rss::RequestService::CrossOriginFollowUpDenied, 'denied' },
        ->(**) { hit }
      )
      allow(Html2rss::Log).to receive(:debug)

      described_class.best_feed_response(page_url:, request_session: session, html: '', max_probes: 2)

      expect(Html2rss::Log).to have_received(:debug).with(
        'Syndication::Discovery: probe skipped host=example.com ' \
        '(Html2rss::RequestService::CrossOriginFollowUpDenied)'
      )
    end

    it 'logs a structured selection event with the chosen feed URL' do
      allow(session).to receive(:follow_up).and_return(hit)
      allow(Html2rss::Log).to receive(:info)

      described_class.best_feed_response(page_url:, request_session: session, html: '')

      expect(Html2rss::Log).to have_received(:info).with(
        {
          event_name: 'syndication.discovery.selected',
          host: 'example.com',
          message: 'Syndication::Discovery: host=example.com selected_feed_url=https://example.com/news/atom.xml'
        }.to_json
      )
    end
  end

  describe 'alternate hardening' do
    def urls_for(html, page_url: 'https://example.com/')
      described_class.candidate_urls(page_url:, parsed_body: Nokogiri::HTML5(html)).map(&:to_s)
    end

    it 'reads rel and type as case-insensitive tokens without type parameters', :aggregate_failures do
      urls = urls_for(<<~HTML)
        <head>
          <link REL="Alternate Home" TYPE="Application/RSS+XML; charset=utf-8" href="/a.xml">
          <link rel="alternate" type="application/atom+xml;charset=UTF-8" href="/b.xml">
        </head>
      HTML

      expect(urls.first(2)).to eq(%w[https://example.com/a.xml https://example.com/b.xml])
    end

    it 'accepts JSON Feed alternates typed feed+json or json, in document order with the XML ones' do
      urls = urls_for(<<~HTML)
        <head>
          <link rel="alternate" type="application/feed+json" href="/feed.json">
          <link rel="alternate" type="application/rss+xml" href="/rss.xml">
          <link rel="alternate" type="application/json; charset=utf-8" href="/other.json">
        </head>
      HTML

      expect(urls.first(3)).to eq(%w[https://example.com/feed.json https://example.com/rss.xml
                                     https://example.com/other.json])
    end

    it 'takes application/json only on a rel=alternate link', :aggregate_failures do
      urls = urls_for(<<~HTML)
        <head>
          <link rel="preload" type="application/json" href="/data.json">
          <link rel="alternate" type="text/html" href="/page-two">
          <link type="application/json" href="/bare.json">
        </head>
      HTML

      expect(urls).not_to include('https://example.com/data.json', 'https://example.com/page-two',
                                  'https://example.com/bare.json')
    end

    it 'reads alternates in the body and keeps every link per type', :aggregate_failures do
      urls = urls_for(<<~HTML)
        <body>
          <link rel="alternate" type="application/rss+xml" href="/one.xml">
          <div><link rel="alternate" type="application/rss+xml" href="/two.xml"></div>
        </body>
      HTML

      expect(urls.first(2)).to eq(%w[https://example.com/one.xml https://example.com/two.xml])
    end

    it 'skips comment feeds and REST endpoints', :aggregate_failures do
      urls = urls_for(<<~HTML)
        <head>
          <link rel="alternate" type="application/rss+xml" href="/feed/comments/">
          <link rel="alternate" type="application/rss+xml" title="Site &raquo; Comments Feed" href="/c.xml">
          <link rel="alternate" type="application/json" href="/wp-json/wp/v2/posts/1">
          <link rel="alternate" type="application/json" href="/?rest_route=/wp/v2/posts/1">
          <link rel="alternate" type="application/rss+xml" href="/real.xml">
        </head>
      HTML

      expect(urls.first).to eq('https://example.com/real.xml')
      expect(urls.grep(%r{comments|/c\.xml|wp-json|rest_route})).to be_empty
    end

    it 'takes an off-origin alternate in the body as it would in the head, but never an off-origin anchor',
       :aggregate_failures do
      urls = urls_for(<<~HTML)
        <body>
          <link rel="alternate" type="application/feed+json" href="https://other.example.net/f.json">
          <a href="https://elsewhere.example.net/x.rss">x</a>
        </body>
      HTML

      expect(urls.first).to eq('https://other.example.net/f.json')
      expect(urls).not_to include('https://elsewhere.example.net/x.rss')
    end

    it 'ignores commented-out alternates in raw html' do
      html = '<!-- <link rel="alternate" type="application/rss+xml" href="/old.xml"> -->'
      urls = described_class.candidate_urls(page_url: 'https://example.com/', html:).map(&:to_s)

      expect(urls).not_to include('https://example.com/old.xml')
    end

    it 'ranks head alternates before body ones and keeps a comments host as a candidate', :aggregate_failures do
      urls = urls_for(<<~HTML)
        <head>
          <link rel="alternate" type="application/rss+xml" href="https://comments.example.com/feed">
          <link rel="alternate" type="application/rss+xml" href="/head.xml">
        </head>
        <body><link rel="alternate" type="application/rss+xml" href="/body.xml"></body>
      HTML

      expect(urls.first(3)).to eq(%w[https://comments.example.com/feed https://example.com/head.xml
                                     https://example.com/body.xml])
    end

    it 'keeps advertised cross-origin feeds as https and drops unresolvable links', :aggregate_failures do
      urls = urls_for(<<~HTML)
        <head>
          <link rel="alternate" type="application/rss+xml" href="javascript:void(0)">
          <link rel="alternate" type="application/rss+xml" href="http://feeds.example.net/show.xml">
          <link rel="alternate" type="application/rss+xml" href="/same.xml">
        </head>
      HTML

      expect(urls.first(2)).to eq(%w[https://feeds.example.net/show.xml https://example.com/same.xml])
      expect(urls.grep(/javascript/)).to be_empty
    end

    it 'keeps the scheme of a same-origin alternate and skips non-web feed-shaped anchors', :aggregate_failures do
      doc = Nokogiri::HTML5(
        '<link rel="alternate" type="application/rss+xml" href="/a.xml"><a href="data:text/b.xml">b</a>'
      )
      urls = described_class.candidate_urls(page_url: 'http://example.com/', parsed_body: doc).map(&:to_s)

      expect(urls.first).to eq('http://example.com/a.xml')
      expect(urls).not_to include(a_string_matching(/data:/))
    end

    it 'ranks feed-shaped <a href> links after alternates and before path guesses', :aggregate_failures do
      urls = urls_for(<<~HTML)
        <head><link rel="alternate" type="application/rss+xml" href="/alt.xml"></head>
        <body>
          <a href="/sitemap.xml">Sitemap</a>
          <a href="/blog/updates.rss">RSS</a>
          <a href="/?feed=rss2">WP</a>
          <a href="/feeds/posts/default">Blogger</a>
          <a href="/index.php?id=1&type=100">Typo3</a>
          <a href="https://other.example.net/x.rss">Elsewhere</a>
          <a href="/about">About</a>
        </body>
      HTML

      expect(urls.first(5)).to eq(%w[https://example.com/alt.xml https://example.com/blog/updates.rss
                                     https://example.com/?feed=rss2 https://example.com/feeds/posts/default
                                     https://example.com/index.php?id=1&type=100])
      expect(urls).not_to include('https://example.com/sitemap.xml', 'https://other.example.net/x.rss')
      expect(urls.index('https://example.com/feed')).to be > 4
    end
  end

  describe '.best_feed_response' do
    let(:page_url) { 'https://example.com/' }
    let(:feed_body) { '<?xml version="1.0"?><rss version="2.0"><channel><title>x</title></channel></rss>' }
    let(:session) do
      Class.new do
        attr_reader :requested, :relations, :origins

        def initialize(feed_body)
          (@feed_body = feed_body) && (@requested = []) && (@relations = {}) && (@origins = [])
        end

        def follow_up(url:, relation: nil, origin_url: nil, **)
          @origins << origin_url.to_s
          @requested << url.to_s
          @relations[url.to_s] = relation
          feed = url.to_s == 'https://example.com/moved'
          Html2rss::RequestService::Response.new(
            body: feed ? @feed_body : '<html><body>no</body></html>',
            headers: { 'content-type' => feed ? 'application/rss+xml' : 'text/html' }, status: 200, url:
          )
        end
      end.new(feed_body)
    end

    def discover(html, **)
      described_class.best_feed_response(page_url:, request_session: session, parsed_body: Nokogiri::HTML5(html), **)
    end

    it 'follows a meta refresh only after every other candidate was probed', :aggregate_failures do
      response = discover('<head><meta http-equiv="Refresh" content="0; url=/moved"></head>')

      expect(response.url.to_s).to eq('https://example.com/moved')
      expect(session.requested.last).to eq('https://example.com/moved')
      expect(session.requested.first(3)).to eq(%w[https://example.com/feed https://example.com/feed.xml
                                                  https://example.com/rss])
      expect(session.requested.count('https://example.com/moved')).to eq(1)
    end

    it 'does not follow the refresh when a candidate is already a feed', :aggregate_failures do
      html = '<head><link rel="alternate" type="application/rss+xml" href="/moved">' \
             '<meta http-equiv="refresh" content="0;url=/other"></head>'

      expect(discover(html).url.to_s).to eq('https://example.com/moved')
      expect(session.requested).to eq(%w[https://example.com/moved])
    end

    it 'follows one hop only and never reads the refreshed page for another', :aggregate_failures do
      expect(discover('<head><meta http-equiv="refresh" content="0;url=/hop"></head>')).to be_nil
      expect(session.requested.count { _1.end_with?('/hop') }).to eq(1)
      expect(session.requested.last).to eq('https://example.com/hop')
    end

    it 'reads the raw html and the extra paths when no document is given', :aggregate_failures do
      html = '<link rel="alternate" href="/x.rss">'
      described_class.best_feed_response(page_url:, request_session: session, html:, extra_paths: ['/custom'])

      expect(session.requested.first).to eq('https://example.com/x.rss')
      expect(session.requested).to include('https://example.com/custom')
      expect(session.origins.uniq).to eq([page_url])
    end

    it 'asks no extra request without a refresh and reads the page origin for the probes', :aggregate_failures do
      expect(discover('<head></head>')).to be_nil
      expect(session.requested.size).to eq(described_class.candidate_urls(page_url:).size)
      expect(session.requested.first(2)).to eq(%w[https://example.com/feed https://example.com/feed.xml])
    end

    it 'probes advertised alternates as advertised feeds and caps the probes at max_probes', :aggregate_failures do
      html = '<head><link rel="alternate" type="application/rss+xml" href="https://feeds.example.net/a.xml"></head>'
      discover(html, max_probes: 1)

      expect(session.requested).to eq(%w[https://feeds.example.net/a.xml])
      expect(session.relations.values).to eq([:advertised_feed])
    end

    it 'follows the refresh when a probe is left under max_probes after every candidate', :aggregate_failures do
      html = '<head><meta http-equiv="refresh" content="0;url=/moved"></head>'
      size = described_class.candidate_urls(page_url:).size

      expect(discover(html, max_probes: size + 1).url.to_s).to eq('https://example.com/moved')
      expect(session.requested.size).to eq(size + 1)
    end

    it 'does not follow the refresh when the candidates used every probe', :aggregate_failures do
      html = '<head><meta http-equiv="refresh" content="0;url=/moved"></head>'
      size = described_class.candidate_urls(page_url:).size

      expect(discover(html, max_probes: size)).to be_nil
      expect(session.requested).not_to include('https://example.com/moved')
    end

    it 'skips the refresh when max_probes cut the probing short' do
      discover('<head><meta http-equiv="refresh" content="0;url=/moved"></head>', max_probes: 2)

      expect(session.requested).not_to include('https://example.com/moved')
    end

    it 'does not follow a refresh off the page origin' do
      html = '<head><meta http-equiv="refresh" content="0;url=https://other.example.net/"></head>'
      allow(session).to receive(:follow_up).and_wrap_original do |original, url:, **kwargs|
        raise Html2rss::RequestService::CrossOriginFollowUpDenied, 'no' if url.host != 'example.com'

        original.call(url:, **kwargs)
      end

      expect(discover(html)).to be_nil
    end
  end
end

# rubocop:enable RSpec/ExampleLength
