# frozen_string_literal: true

RSpec.describe Html2rss::AutoSource::LinkDestination::NoisePolicy do
  subject(:policy) { described_class.new(link_resolver:) }

  let(:base_url) { 'https://example.com/articles/' }
  let(:link_resolver) { Html2rss::AutoSource::Scoring::LinkResolver.new(base_url) }
  let(:anchor_for) { ->(html) { Html2rss::Html::SST::Normalizer.call(html, vocabulary: all_scope).root.find(&:link?) } }

  describe '#noise_anchor? with a list-level label' do
    let(:link_resolver) { Html2rss::AutoSource::Scoring::LinkResolver.new(base_url, vocabulary: Html2rss::Vocabulary[:vi]) }
    let(:noise) do
      lambda do |path, text = 'Xem tất cả', heading_anchor: false|
        facts = link_resolver.destination_facts(path)
        policy.noise_anchor?(text:, destination_facts: facts, heading_anchor:)
      end
    end

    it 'rejects a short plain section path, never another label or a longer or hyphenated one', :aggregate_failures do
      expect(%w[/sports /world/politics].map { noise.call(_1) }).to all(be(true))
      expect(['/sports/real-story-slug', '/', '/a/b/c', '/tin-tuc/the-thao', '/page2', '/feed_all', '/index.html',
              '/news/2024/summary'].map { noise.call(_1) }).to all(be(false))
    end

    it 'keeps a link with an identifying query eligible, and reads a tracking-only query as a hub',
       :aggregate_failures do
      expect(%w[/read?id=123 /view?id=1 /detail?id=1 /show?aid=1 /read?p=1].map { noise.call(_1) }).to all(be(false))
      expect(%w[/sports?utm_source=x /sports?page=2 /sports?sort=new /sports?lang=vi].map { noise.call(_1) })
        .to all(be(true))
    end

    it 'keeps a heading anchor, a shared label and an ordinary text eligible', :aggregate_failures do
      expect(noise.call('/sports', heading_anchor: true)).to be(false)
      expect(['Read more', 'Đọc tiếp'].map { noise.call('/sports', _1) }).to all(be(false))
      expect(noise.call('/sports', 'Open this story right now')).to be(false)
    end

    it 'keeps a content path or a post suffix eligible', :aggregate_failures do
      expect(noise.call('/news/story')).to be(false)
      expect(noise.call('/articles/one')).to be(false)
    end
  end

  describe '#noise_anchor?' do
    it 'rejects taxonomy destinations', :aggregate_failures do
      facts = link_resolver.destination_facts('/category/security')
      expect(policy.noise_anchor?(text: 'Security', destination_facts: facts)).to be(true)
    end

    it 'keeps content permalinks eligible' do
      facts = link_resolver.destination_facts('/news/2024/platform-launch-notes')
      expect(policy.noise_anchor?(text: 'Platform launch notes', destination_facts: facts)).to be(false)
    end

    it 'rejects utility-prefix labels on high-confidence utility destinations' do
      facts = link_resolver.destination_facts('/login')
      expect(policy.noise_anchor?(text: 'Login to continue', destination_facts: facts)).to be(true)
    end

    it 'rejects icon-only anchors' do # rubocop:disable RSpec/ExampleLength
      doc = Html2rss::Html::SST::Normalizer.call(<<~HTML, vocabulary: all_scope)
        <html><body><article><a href="/news/2024/platform-launch-notes"><img src="/i.png"></a></article></body></html>
      HTML
      anchor = doc.root.find(&:link?)
      facts = link_resolver.destination_facts(anchor)

      expect(policy.noise_anchor?(text: '', destination_facts: facts, anchor:)).to be(true)
    end

    it 'rejects an anchor a sighted reader does not see', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      verdict = lambda do |attributes|
        anchor = anchor_for.call(%(<a href="/news/2024/harbor-tour" #{attributes}>Harbor tour audio</a>))
        policy.noise_anchor?(text: 'Harbor tour audio', destination_facts: link_resolver.destination_facts(anchor),
                             anchor:)
      end

      concealed = ['class="h-offscreen h-offscreen-focusable"', 'class="sr-only"', 'hidden', 'style="display: none"',
                   'style="position:absolute;left:-9999px"', 'style="position:absolute;clip:rect(0,0,0,0)"',
                   'style="content-visibility:hidden"', 'style="font-size:1px"']
      expect(concealed.map(&verdict)).to all(be(true))
      expect(verdict.call('class="teaser" aria-hidden="true"')).to be(false)
      expect(verdict.call('style="position:relative;left:-2000px"')).to be(false)
    end

    it 'rejects when caller reports a utility landmark ancestor' do # rubocop:disable RSpec/ExampleLength
      facts = link_resolver.destination_facts('/news/2024/platform-launch-notes')

      expect(
        policy.noise_anchor?(
          text: 'Related',
          destination_facts: facts,
          utility_landmark_ancestor: true
        )
      ).to be(true)
    end

    it 'suppresses utility chrome text on weak destinations off the heading' do
      facts = link_resolver.destination_facts('/widget-xyz-detail')
      expect(policy.noise_anchor?(text: 'Contact', destination_facts: facts, heading_anchor: false)).to be(true)
    end

    it 'keeps heading-linked utility labels when the destination is not high-confidence utility' do
      facts = link_resolver.destination_facts('/widget-xyz-detail')
      expect(policy.noise_anchor?(text: 'Contact', destination_facts: facts, heading_anchor: true)).to be(false)
    end

    context 'without destination facts' do
      it 'treats the anchor as noise' do
        expect(policy.noise_anchor?(text: 'Read more', destination_facts: nil)).to be(true)
      end
    end

    # Each row isolates one eligibility clause: [label, href, text, options, expected].
    {
      'short utility label at three words' => ['/about', 'About us here', { heading_anchor: true }, true],
      'short utility label at four words' => ['/about', 'About us here now', { heading_anchor: true }, false],
      'short utility label with blank text' => ['/about', '', { heading_anchor: true }, true],
      'short utility label excluded on content routes' => ['/news/about', 'About', { heading_anchor: true }, false],
      'short utility label excluded by strong post suffix' =>
        ['/misc/dating/press/big-news-story-here', 'Dating', { heading_anchor: true }, false],
      'recommended chrome on a shallow content route' => ['/news', 'Recommended for you', {}, true],
      'recommended chrome suppressed on a heading' => ['/news', 'Recommended for you', { heading_anchor: true }, false],
      'recommended chrome requires a shallow route' =>
        ['/news/2024/platform-launch-notes', 'Recommended for you', {}, false],
      'utility prefix with several words on a high-confidence destination' =>
        ['/login', 'Subscribe to our weekly newsletter today', { heading_anchor: true }, true],
      'utility prefix on a weak destination is kept' =>
        ['/widget-xyz-detail', 'Subscribe to our newsletter', { heading_anchor: true }, false],
      'utility label on a vanity destination' =>
        ['/signup', 'Sign up for our weekly updates now', { heading_anchor: true }, true],
      'non-utility text on a vanity destination is kept' =>
        ['/signup', 'Read our weekly updates now', { heading_anchor: true }, false],
      'utility label on a weak destination is kept' =>
        ['/widget-xyz-detail', 'Sign up for our weekly updates now', { heading_anchor: true }, false],
      'taxonomy destinations are noise for any text' =>
        ['/category/security', 'Latest security research roundup', {}, true],
      'short utility label with nil text' => ['/about', nil, { heading_anchor: true }, true],
      'utility chrome text is kept on shallow content routes' => ['/news', 'Share', {}, false],
      'utility chrome text is kept on content routes' => ['/news/2024/platform-launch-notes', 'Share', {}, false],
      'utility chrome text is kept under a strong post suffix' =>
        ['/misc/press/big-news-story-here', 'Share', {}, false],
      'utility chrome text suppressed on weak routes off the heading' => ['/widget-xyz-detail', 'Share', {}, true],
      'headline opening with a utility word on a non-content route is kept' =>
        ['/widget-xyz-detail', 'Contact tracing app fails again in the capital', {}, false],
      'short utility label with a trailing word on a weak route is noise' =>
        ['/widget-xyz-detail', 'Contact us', {}, true],
      'non-utility text on a weak route is kept' => ['/widget-xyz-detail', 'Read the report', {}, false],
      'call to action on a weak route is noise' =>
        ['/widget-xyz-detail', 'Subscribe to our newsletter', {}, true],
      'call to action under a content route is kept' =>
        ['/news/2024/platform-launch-notes', 'Subscribe to our newsletter', {}, false],
      'call to action under a strong post suffix is kept' =>
        ['/misc/press/big-news-story-here', 'Subscribe to our newsletter', {}, false],
      'call to action on a heading is kept' =>
        ['/widget-xyz-detail', 'Subscribe to our newsletter', { heading_anchor: true }, false]
    }.each do |label, (href, text, options, expected)|
      it "classifies #{label}" do
        facts = link_resolver.destination_facts(href)
        expect(policy.noise_anchor?(text:, destination_facts: facts, **options)).to be(expected)
      end
    end

    # Sentence-form calls to action are noise; headlines that merely open with the same word are kept.
    [
      'Subscribe to our newsletter', 'Share this article with friends', 'Log in to leave a comment',
      'Contact us for more information', 'Join our community of readers', 'Abonnieren Sie unseren Newsletter',
      'Mitglied werden und profitieren', 'Kommentare zum Artikel'
    ].each do |text|
      it "rejects the call to action #{text.inspect} on a weak route" do
        facts = link_resolver.destination_facts('/widget-xyz-detail')
        expect(policy.noise_anchor?(text:, destination_facts: facts)).to be(true)
      end
    end

    [
      'Contact tracing app fails', 'Join the debate on tax', 'Share prices fall', 'Plus Size Fashion Week',
      'Plus de 100 morts'
    ].each do |text|
      it "keeps the headline #{text.inspect} on a weak route" do
        facts = link_resolver.destination_facts('/widget-xyz-detail')
        expect(policy.noise_anchor?(text:, destination_facts: facts)).to be(false)
      end
    end

    context 'with icon-only anchors' do
      let(:facts) { link_resolver.destination_facts('/news/2024/platform-launch-notes') }

      it 'rejects an image anchor with symbol-only text' do
        anchor = anchor_for.call('<html><body><a href="/x"><img src="/i.png"></a></body></html>')
        expect(policy.noise_anchor?(text: '→', destination_facts: facts, anchor:)).to be(true)
      end

      it 'rejects an image anchor with nil text' do
        anchor = anchor_for.call('<html><body><a href="/x"><img src="/i.png"></a></body></html>')
        expect(policy.noise_anchor?(text: nil, destination_facts: facts, anchor:)).to be(true)
      end

      it 'keeps an icon anchor that carries a word' do
        anchor = anchor_for.call('<html><body><a href="/x"><img src="/i.png"></a></body></html>')
        expect(policy.noise_anchor?(text: 'Read', destination_facts: facts, anchor:)).to be(false)
      end

      it 'keeps an anchor without icon children' do
        anchor = anchor_for.call('<html><body><a href="/x"><span></span></a></body></html>')
        expect(policy.noise_anchor?(text: '', destination_facts: facts, anchor:)).to be(false)
      end

      it 'keeps an empty-text anchor when no anchor node is given' do
        expect(policy.noise_anchor?(text: '', destination_facts: facts, anchor: nil)).to be(false)
      end
    end
  end

  describe '#noise_anchor? for a label noun of a page-only language' do
    let(:verdict) do
      lambda do |lang, label, html|
        resolver = Html2rss::AutoSource::Scoring::LinkResolver.new(base_url, vocabulary: Html2rss::Vocabulary[lang])
        root = Html2rss::Html::SST::Normalizer.call("<html><body><div>#{html}</div></body></html>",
                                                    vocabulary: Html2rss::Vocabulary[lang]).root
        anchor = root.find { |node| node.link? && node.visible_text.to_s.strip == label }
        described_class.new(link_resolver: resolver)
                       .noise_anchor?(text: label, destination_facts: resolver.destination_facts(anchor), anchor:,
                                      container: root.find { |node| node.name == :div })
      end
    end

    it 'keeps the only link of a card with an unlinked heading, and drops it without a heading or beside a link', # rubocop:disable RSpec/ExampleLength
       :aggregate_failures do
      { zh: '评论', ko: '구독' }.each do |lang, label|
        link = %(<a href="/story-1">#{label}</a>)
        expect(verdict.call(lang, label, "<h3>Harbor ferry timetable changes</h3>#{link}")).to be(false), lang.to_s
        expect(verdict.call(lang, label, link)).to be(true), lang.to_s
        expect(verdict.call(lang, label, "<h3> </h3>#{link}")).to be(true), lang.to_s
        expect(verdict.call(lang, label, %(<h3>Harbor ferry timetable changes</h3>#{link}<a href="/c-1">More</a>)))
          .to be(true), lang.to_s
      end
    end

    it 'drops the label when the caller gives no card', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      resolver = Html2rss::AutoSource::Scoring::LinkResolver.new(base_url, vocabulary: Html2rss::Vocabulary[:zh])
      html = '<html><body><div><h3>Harbor ferry timetable</h3><a href="/story-1">评论</a></div></body></html>'
      root = Html2rss::Html::SST::Normalizer.call(html, vocabulary: Html2rss::Vocabulary[:zh]).root
      anchor = root.find(&:link?)
      facts = resolver.destination_facts(anchor)
      policy = described_class.new(link_resolver: resolver)

      expect(policy.noise_anchor?(text: '评论', destination_facts: facts, anchor:)).to be(true)
      expect(policy.noise_anchor?(text: '评论', destination_facts: facts, anchor:, container: root)).to be(false)
    end

    it 'keeps today\'s verdict for a shared language and an unlabeled page', :aggregate_failures do
      [[:en, 'Comments'], [nil, 'Comments'], [:de, 'Kommentare']].each do |lang, label|
        html = %(<h3>Harbor ferry timetable changes</h3><a href="/story-1">#{label}</a>)
        expect(verdict.call(lang, label, html)).to be(true), label
      end
    end
  end
end
