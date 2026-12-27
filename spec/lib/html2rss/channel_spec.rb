# frozen_string_literal: true

# rubocop:disable RSpec/MultipleMemoizedHelpers

require 'timecop'

RSpec.describe Html2rss::Channel do
  subject(:instance) { described_class.from_response(response, overrides:) }

  let(:overrides) { {} }
  let(:response) { build_response.call(body:, headers:, url:) }
  let(:body) { '' }
  let(:headers) { default_headers }
  let(:url) { Html2rss::Url.from_absolute('https://example.com') }
  let(:build_response) do
    lambda do |body:, headers:, url:|
      Html2rss::RequestService::Response.new(body:, headers:, url:)
    end
  end
  let(:default_headers) do
    {
      'content-type' => 'text/html',
      'cache-control' => 'max-age=120, private, must-revalidate',
      'last-modified' => 'Tue, 01 Jan 2019 00:00:00 GMT'
    }
  end
  let(:build_html_with_meta) { ->(name:, content:) { "<head><meta name=\"#{name}\" content=\"#{content}\"></head>" } }
  let(:build_html_with_property) do
    ->(property:, content:) { "<head><meta property=\"#{property}\" content=\"#{content}\"></head>" }
  end
  let(:page) { ->(head: [], body: []) { "<html><head>#{head.join}</head><body>#{body.join}</body></html>" } }
  let(:channel_for) do
    lambda do |html, overrides = {}|
      described_class.from_response(build_response.call(body: html, headers:, url:), overrides:)
    end
  end
  let(:json_ld) { ->(object) { %(<script type="application/ld+json">#{JSON.generate(object)}</script>) } }

  # Shared examples for override behavior
  shared_examples 'returns overridden value' do |method, override_key, expected_value|
    context "when overrides[:#{override_key}] is present" do
      let(:overrides) { { override_key => expected_value } }

      it { expect(instance.public_send(method)).to eq(expected_value) }
    end
  end

  shared_examples 'falls back to meta content' do |method, meta_name, expected_content|
    context "with #{meta_name} meta tag" do
      let(:body) { build_html_with_meta.call(name: meta_name, content: expected_content) }

      it { expect(instance.public_send(method)).to eq(expected_content) }
    end
  end

  describe '#title' do
    context 'with a title' do
      let(:body) { '<html><head><title>Example</title></head></html>' }

      it 'extracts the title' do
        expect(instance.title).to eq('Example')
      end
    end

    context 'with a title containing extra spaces' do
      let(:body) { '<html><head><title>  Example   Title  </title></head></html>' }

      it 'extracts and strips the title' do
        expect(instance.title).to eq('Example Title')
      end
    end

    context 'without a title' do
      let(:body) { '<html><head></head></html>' }

      it 'generates a title from the URL' do
        expect(instance.title).to eq('example.com')
      end
    end

    context 'without a title and with invalid UTF-8 bytes in the URL' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com/%FF/x') }

      it 'generates a valid title from the URL' do
        expect(instance.title).to eq("example.com: \uFFFD X")
      end
    end

    it_behaves_like 'returns overridden value', :title, :title, 'Custom Title'

    context 'with empty title tag' do
      let(:body) { '<html><head><title></title></head></html>' }

      it 'generates a title from the URL' do
        expect(instance.title).to eq('example.com')
      end
    end

    context 'with fallback candidates' do
      let(:head) do
        ['<title>Example | Site</title>', '<meta property="og:title" content="Open Graph">',
         '<meta name="twitter:title" content="Twitter">', '<meta property="og:site_name" content="Site Name">']
      end
      let(:heading) { ['<h1>Heading</h1>', '<h1>Second</h1>'] }

      # rubocop:disable-next RSpec/ExampleLength -- one fallback order, one step per candidate
      it 'keeps <title> as written, then og:title, twitter:title, h1, site name and URL', :aggregate_failures do
        expect(channel_for.call(page.call(head:, body: heading)).title).to eq('Example | Site')
        expect(channel_for.call(page.call(head: head.drop(1), body: heading)).title).to eq('Open Graph')
        expect(channel_for.call(page.call(head: head.drop(2), body: heading)).title).to eq('Twitter')
        expect(channel_for.call(page.call(head: head.drop(3), body: heading)).title).to eq('Heading')
        expect(channel_for.call(page.call(head: head.drop(3))).title).to eq('Site Name')
        expect(channel_for.call(page.call).title).to eq('example.com')
      end

      it 'lets the config title win over every candidate' do
        expect(channel_for.call(page.call(head:, body: heading), { title: 'Config' }).title).to eq('Config')
      end

      it 'treats a blank <title> or og:title as missing and reads og:title from a name attribute' do
        html = page.call(head: ['<title>  </title>', '<meta property="og:title" content="  ">',
                                '<meta name="og:title" content="Named">'])
        expect(channel_for.call(html).title).to eq('Named')
      end
    end

    context 'with a site suffix on a fallback title' do
      {
        'How we rebuilt our feed parser from scratch | Example Blog' => 'How we rebuilt our feed parser from scratch',
        'How we rebuilt our feed parser from scratch - Example' => 'How we rebuilt our feed parser from scratch',
        'How we rebuilt our feed parser from scratch – Example' => 'How we rebuilt our feed parser from scratch',
        'How we rebuilt our feed parser from scratch — Example' => 'How we rebuilt our feed parser from scratch',
        'Example » Release notes for the spring update' => 'Release notes for the spring update',
        'Example Blog | Site' => 'Example Blog | Site',
        'Our latest news | Example' => 'Our latest news | Example',
        'Five words in this title | Example' => 'Five words in this title',
        'Four words here now | Example' => 'Four words here now | Example',
        'Example Blog | Five words in this suffix' => 'Five words in this suffix',
        'Three word cut | Then a longer suffix here' => 'Three word cut | Then a longer suffix here',
        'News » Sport' => 'Sport',
        'Big News » Sport' => 'Big News » Sport',
        'Long-form essays on feeds' => 'Long-form essays on feeds'
      }.each do |raw, expected|
        it "reads #{raw.inspect} as #{expected.inspect}" do
          html = page.call(head: [%(<meta property="og:title" content="#{raw}">)])
          expect(channel_for.call(html).title).to eq(expected)
        end
      end

      it 'cuts a long run of separators in linear time' do
        html = page.call(head: [%(<meta property="og:title" content="#{' - a' * 10_000}">)])
        expect { Timeout.timeout(2) { channel_for.call(html).title } }.not_to raise_error
      end

      it 'keeps the suffix on a <title>' do
        html = page.call(head: ['<title>How we rebuilt our feed parser from scratch | Example Blog</title>'])
        expect(channel_for.call(html).title).to eq('How we rebuilt our feed parser from scratch | Example Blog')
      end
    end

    context 'with site name candidates' do
      let(:head) do
        [json_ld.call({ '@type' => 'WebSite', 'publisher' => { '@type' => 'Organization', 'name' => 'Publisher' } }),
         '<meta property="og:site_name" content="OG Site">', '<meta name="application-name" content="App">',
         '<meta name="apple-mobile-web-app-title" content="Apple">']
      end

      it 'prefers JSON-LD publisher, og:site_name, application-name, apple-mobile-web-app-title', :aggregate_failures do
        expect((0..3).map { |index| channel_for.call(page.call(head: head.drop(index))).title })
          .to eq(['Publisher', 'OG Site', 'App', 'Apple'])
      end

      it 'skips a publisher whose name is not text' do
        html = page.call(head: [json_ld.call({ 'publisher' => { 'name' => { 'name' => 'Nested' } } })])
        expect(channel_for.call(html).title).to eq('example.com')
      end

      it 'reads a publisher given as a string or a list' do
        expect(%w[String List].map do |kind|
          publisher = kind == 'String' ? 'Plain' : [{ 'name' => 'Listed' }]
          channel_for.call(page.call(head: [json_ld.call({ 'publisher' => publisher })])).title
        end).to eq(%w[Plain Listed])
      end
    end
  end

  describe '#language' do
    let(:headers) { { 'content-language' => nil, 'content-type': 'text/html' } }

    context 'with <html lang> attribute' do
      let(:body) { '<!doctype html><html lang="fr"><body></body></html>' }

      it 'extracts the language' do
        expect(instance.language).to eq('fr')
      end
    end

    context 'with a content-language header' do
      let(:headers) { { 'content-language' => 'en-US', 'content-type': 'text/html' } }

      it 'extracts the language' do
        expect(instance.language).to eq('en')
      end
    end

    { 'DE' => 'de', 'ZH-tw' => 'zh', 'En-US' => 'en' }.each do |tag, expected|
      context "with the mixed-case content-language tag #{tag}" do
        let(:headers) { { 'content-language' => tag, 'content-type': 'text/html' } }

        it 'extracts the lowercase language' do
          expect(instance.language).to eq(expected)
        end
      end
    end

    context 'with a differently cased content-language header name' do
      let(:headers) { { 'content-type': 'text/html', 'Content-Language' => 'de' } }

      it 'extracts the language' do
        expect(instance.language).to eq('de')
      end
    end

    context 'with an uppercase content-language header and a root lang' do
      let(:headers) { { 'Content-Language' => 'DE', 'content-type': 'text/html' } }
      let(:body) { '<html lang="fr"><body></body></html>' }

      it 'prefers the header' do
        expect(instance.language).to eq('de')
      end
    end

    context 'with an uppercase content-language list' do
      let(:headers) { { 'content-language' => 'DE, EN', 'content-type': 'text/html' } }

      it 'extracts the first language' do
        expect(instance.language).to eq('de')
      end
    end

    context 'with an uppercase three-letter content-language tag' do
      let(:headers) { { 'content-language' => 'JAV', 'content-type': 'text/html' } }
      let(:body) { '<html lang="fr"><body></body></html>' }

      it 'keeps it invalid and reads the root lang' do
        expect(instance.language).to eq('fr')
      end
    end

    context 'with a Kelvin-sign content-language tag' do
      let(:headers) { { 'content-language' => "\u212Ao", 'content-type': 'text/html' } }
      let(:body) { '<html></html>' }

      it 'does not fold it to ASCII' do
        expect(instance.language).to be_nil
      end
    end

    duplicate_header_cases = {
      'jav before de' => [{ 'Content-Language' => 'jav', 'content-language' => 'de' }, 'de'],
      'de before jav' => [{ 'content-language' => 'de', 'Content-Language' => 'jav' }, 'de'],
      'cased pair, no exact key' => [{ 'Content-Language' => 'jav', 'CONTENT-LANGUAGE' => 'de' }, nil]
    }

    duplicate_header_cases.each do |name, (extra, expected)|
      context "with duplicate content-language headers (#{name})" do
        let(:headers) { extra.merge('content-type': 'text/html') }
        let(:body) { '<html></html>' }

        it 'uses the exact-name header first, else the first match' do
          expect(instance.language).to eq(expected)
        end
      end
    end

    context 'with a content-language list' do
      let(:headers) { { 'content-language' => 'de, en', 'content-type': 'text/html' } }

      it 'extracts the first language' do
        expect(instance.language).to eq('de')
      end
    end

    context 'with a three-letter content-language tag' do
      let(:headers) { { 'content-language' => 'jav', 'content-type': 'text/html' } }
      let(:body) { '<html lang="fr"><body></body></html>' }

      it 'does not reduce it to a two-letter tag and reads the root lang instead' do
        expect(instance.language).to eq('fr')
      end
    end

    %w[jav fry].each do |tag|
      context "with the content-language tag #{tag} and no root lang" do
        let(:headers) { { 'content-language' => tag, 'content-type': 'text/html' } }
        let(:body) { '<html></html>' }

        it 'extracts nil' do
          expect(instance.language).to be_nil
        end
      end
    end

    context 'without a language' do
      let(:body) { '<html></html>' }

      it 'extracts nil' do
        expect(instance.language).to be_nil
      end
    end

    it_behaves_like 'returns overridden value', :language, :language, 'es'

    context 'with a root lang and a different nested lang' do
      let(:body) { '<html lang="de-AT"><body><blockquote lang="fr">Bonjour</blockquote></body></html>' }

      it 'keeps the root value as written' do
        expect(instance.language).to eq('de-AT')
      end
    end

    context 'without a root lang but with a nested lang' do
      let(:body) { '<html><body><blockquote lang="fr">Bonjour</blockquote></body></html>' }

      it 'extracts nil' do
        expect(instance.language).to be_nil
      end
    end

    context 'with a blank root lang' do
      let(:body) { '<html lang="  "><body><div lang="fr">Bonjour</div></body></html>' }

      it 'extracts nil' do
        expect(instance.language).to be_nil
      end
    end

    context 'when resolved on its own, as the heuristics scope by it' do
      let(:body) { '<html lang="de-AT"><body></body></html>' }
      let(:headers) { { 'content-language' => nil, 'content-type': 'text/html' } }

      it 'reads the root lang as written, with no overrides', :aggregate_failures do
        expect(described_class.language_for(response)).to eq('de-AT')
        expect(described_class.language_for(response, {})).to eq('de-AT')
        expect(described_class.language_for(response)).to eq(described_class.from_response(response).language)
      end

      it 'lets an override win, and ignores a nil one', :aggregate_failures do
        expect(described_class.language_for(response, { language: 'sv' })).to eq('sv')
        expect(described_class.language_for(response, { language: nil })).to eq('de-AT')
      end

      it 'reduces a content-language header to a String of two letters', :aggregate_failures do
        headers = { 'content-language' => 'en-US', 'content-type': 'text/html' }
        with_header = build_response.call(body:, headers:, url:)

        expect(described_class.language_for(with_header)).to eq('en').and be_a(String)
      end
    end

    context 'with a content-language header and a different root lang' do
      let(:headers) { { 'content-language' => 'en-US', 'content-type': 'text/html' } }
      let(:body) { '<html lang="fr"><body></body></html>' }

      it 'prefers the header' do
        expect(instance.language).to eq('en')
      end
    end

    context 'with page language candidates' do
      let(:headers) { { 'content-type' => 'text/html' } }
      let(:head) { ['<meta property="og:locale" content="en_US">', json_ld.call({ 'inLanguage' => 'fr-CA' })] }
      let(:language_of) { ->(html) { channel_for.call(html).language } }

      it 'reads the root lang, then og:locale, then JSON-LD inLanguage', :aggregate_failures do
        expect(language_of.call(page.call(head:).sub('<html>', '<html lang="de">'))).to eq('de')
        expect(language_of.call(page.call(head:))).to eq('en-US')
        expect(language_of.call(page.call(head: head.drop(1)))).to eq('fr-CA')
        expect(language_of.call(page.call)).to be_nil
      end

      it 'resolves the same fallback on its own, and the config language wins', :aggregate_failures do
        response = build_response.call(body: page.call(head:), headers:, url:)
        expect(described_class.language_for(response)).to eq('en-US')
        expect(described_class.language_for(response, { language: 'sv' })).to eq('sv')
      end

      it 'maps three-letter codes to two letters and skips malformed values', :aggregate_failures do
        expect(language_of.call(page.call(head: [json_ld.call({ 'inLanguage' => 'deu' })]))).to eq('de')
        expect(language_of.call(page.call(head: ['<meta property="og:locale" content="fra_FR">']))).to eq('fr-FR')
        expect(language_of.call(page.call(head: ['<meta property="og:locale" content="ger">']))).to eq('de')
        expect(language_of.call(page.call(head: ['<meta property="og:locale" content="English">',
                                                 json_ld.call({ 'inLanguage' => 'nl' })]))).to eq('nl')
      end
    end
  end

  describe '#description' do
    context 'with html_response having a description' do
      let(:body) do
        '<head><meta name="description" content="Example"></head>'
      end

      it 'extracts the description' do
        expect(instance.description).to eq('Example')
      end
    end

    context 'with html_response without having a description' do
      let(:body) { '<head></head>' }

      it 'generates a default description' do
        expect(instance.description).to eq 'Latest items from https://example.com/'
      end
    end

    context 'when overrides[:description] is present and not empty' do
      let(:overrides) { { description: 'Overridden Description' } }

      it 'returns the overridden description' do
        expect(instance.description).to eq('Overridden Description')
      end
    end

    it_behaves_like 'falls back to meta content', :description, 'description', 'Example'

    context 'when overrides[:description] is empty' do
      let(:overrides) { { description: '' } }
      let(:body) { build_html_with_meta.call(name: 'description', content: 'Example') }

      it 'falls back to meta description' do
        expect(instance.description).to eq('Example')
      end
    end

    context 'with description candidates' do
      let(:head) do
        ['<meta property="og:description" content="Open Graph">', '<meta name="twitter:description" content="Twitter">',
         '<meta name="description" content="Meta">',
         json_ld.call({ '@graph' => [{ '@type' => 'WebSite', 'description' => 'JSON-LD' }] })]
      end
      let(:description_of) { ->(index) { channel_for.call(page.call(head: head.drop(index))).description } }

      it 'prefers og:description, twitter:description, meta description, JSON-LD, then the default' do
        expect((0..4).map { description_of.call(_1) })
          .to eq(['Open Graph', 'Twitter', 'Meta', 'JSON-LD', 'Latest items from https://example.com/'])
      end

      it 'reads the description from sloppy JSON-LD (trailing comma, comment framing)' do
        sloppy = %(<script type="application/ld+json"><!--\n{"description": "Repaired",}\n--></script>)

        expect(channel_for.call(page.call(head: [sloppy])).description).to eq('Repaired')
      end

      it 'lets the config description win' do
        expect(channel_for.call(page.call(head:), { description: 'Config' }).description).to eq('Config')
      end

      # rubocop:disable-next RSpec/ExampleLength -- one JSON-LD shape per element
      it 'skips blank, nested, object, malformed and non-JSON-LD script values' do
        tags = [json_ld.call({ '@type' => 'ItemList', 'description' => ' ',
                               'itemListElement' => [{ '@type' => 'Article', 'description' => 'Article' }] }),
                json_ld.call({ 'description' => { 'text' => 'Object' } }),
                '<script type="application/ld+json">{oops</script>', '<script>{"description": "Script"}</script>']
        expect(tags.map { channel_for.call(page.call(head: [_1])).description })
          .to all(eq('Latest items from https://example.com/'))
      end
    end
  end

  describe '#image' do
    context 'with a og:image' do
      let(:body) do
        '<head><meta property="og:image" content="https://example.com/images/rock.jpg" />
</head>'
      end

      it 'extracts the url' do
        expect(instance.image.to_s).to eq('https://example.com/images/rock.jpg')
      end
    end

    context 'without a og:image' do
      let(:body) { '<head></head>' }

      it 'extracts nil' do
        expect(instance.image).to be_nil
      end
    end

    it_behaves_like 'returns overridden value', :image, :image,
                    Html2rss::Url.from_absolute('https://example.com/override.jpg')

    context 'with og:image meta tag' do
      let(:body) { build_html_with_property.call(property: 'og:image', content: 'https://example.com/image.jpg') }

      it 'extracts the image URL' do
        expect(instance.image.to_s).to eq('https://example.com/image.jpg')
      end
    end

    context 'with a relative og:image' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com/blog/post') }
      let(:body) { build_html_with_property.call(property: 'og:image', content: '/img/cover.jpg') }

      it 'resolves it against the page URL' do
        expect(instance.image.to_s).to eq('https://example.com/img/cover.jpg')
      end
    end

    context 'with a path-relative og:image and a <base href>' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com/blog/post') }
      let(:body) do
        '<head><base href="https://cdn.example.org/assets/">' \
          '<meta property="og:image" content="img/cover.jpg"></head>'
      end

      it 'resolves it against the base URL' do
        expect(instance.image.to_s).to eq('https://cdn.example.org/assets/img/cover.jpg')
      end
    end

    context 'with a protocol-relative og:image' do
      let(:url) { Html2rss::Url.from_absolute('http://example.com/') }
      let(:body) { build_html_with_property.call(property: 'og:image', content: '//cdn.example.com/x.jpg') }

      it 'takes the page scheme' do
        expect(instance.image.to_s).to eq('http://cdn.example.com/x.jpg')
      end
    end

    context 'with a data: og:image' do
      let(:body) { build_html_with_property.call(property: 'og:image', content: 'data:image/png;base64,AAAA') }

      it { expect(instance.image).to be_nil }
    end

    context 'with a javascript: og:image' do
      let(:body) { build_html_with_property.call(property: 'og:image', content: 'javascript:alert(1)') }

      it { expect(instance.image).to be_nil }
    end

    context 'with a relative og:image and an image override' do
      let(:overrides) { { image: Html2rss::Url.from_absolute('https://example.com/override.jpg') } }
      let(:body) { build_html_with_property.call(property: 'og:image', content: '/img/cover.jpg') }

      it 'keeps the override' do
        expect(instance.image.to_s).to eq('https://example.com/override.jpg')
      end
    end

    context 'with a relative og:image and a nil image override' do
      let(:overrides) { { image: nil } }
      let(:body) { build_html_with_property.call(property: 'og:image', content: '/img/cover.jpg') }

      it 'falls back to the resolved og:image' do
        expect(instance.image.to_s).to eq('https://example.com/img/cover.jpg')
      end
    end

    context 'without html_response' do
      let(:body) { '' }
      let(:headers) { { 'content-type' => 'application/json' } }

      it 'returns nil' do
        expect(instance.image).to be_nil
      end
    end

    context 'with image candidates' do
      let(:head) do
        ['<meta property="og:image:secure_url" content="/secure.jpg">', '<meta property="og:image" content="/og.jpg">',
         '<meta name="twitter:image" content="/twitter.jpg">', '<link rel="image_src" href="/image-src.jpg">',
         json_ld.call({ 'image' => '/ld.jpg' }), '<link rel="icon" href="/icon.jpg">']
      end
      let(:image_of) { ->(tags, overrides = {}) { channel_for.call(page.call(head: tags), overrides).image&.to_s } }

      it 'prefers og:image:secure_url, og:image, twitter:image, image_src, then JSON-LD, never an icon' do
        expect((0..5).map { image_of.call(head.drop(_1)) })
          .to eq(%w[secure og twitter image-src ld].map { "https://example.com/#{_1}.jpg" } + [nil])
      end

      it 'keeps a square crop that is not a beacon' do
        crops = %w[/hero_1x1.jpg /lead-1x1-640.jpg]
        expect(crops.map { image_of.call([%(<meta property="og:image" content="#{_1}">)]) })
          .to eq(crops.map { "https://example.com#{_1}" })
      end

      it 'keeps the icon apart from the image' do
        expect(channel_for.call(page.call(head:)).icon.to_s).to eq('https://example.com/icon.jpg')
      end

      it 'lets the config image win' do
        config = 'https://example.com/config.jpg'
        expect(image_of.call(head, { image: config })).to eq(config)
      end

      it 'reads JSON-LD ImageObject url, contentUrl and the first of a list' do
        images = [{ 'url' => '/object.jpg' }, { 'contentUrl' => '/content.jpg' }, ['/first.jpg', '/second.jpg']]
        expect(images.map { image_of.call([json_ld.call({ 'image' => _1 })]) })
          .to eq(%w[object content first].map { "https://example.com/#{_1}.jpg" })
      end

      it 'skips beacons, 1x1 placeholders, media files and data: URLs for the next candidate', :aggregate_failures do
        %w[/pixel.gif /img/1x1.png /pixel_1x1.gif /beacon /CLIP.MP4 /track.mp3 data:,A].each do |rejected|
          tags = [%(<meta property="og:image" content="#{rejected}">), '<meta name="twitter:image" content="/ok.jpg">']
          expect(image_of.call(tags)).to eq('https://example.com/ok.jpg')
        end
      end
    end

    context 'with icon candidates' do
      let(:icon_of) do
        ->(*links) { channel_for.call(page.call(head: links)).icon&.to_s&.delete_prefix('https://example.com/') }
      end

      {
        ['rel="shortcut icon"', 'rel="icon"'] => 'b',
        ['rel="apple-touch-icon"', 'rel="shortcut icon"'] => 'b',
        ['rel="apple-touch-icon"', 'rel="Icon"'] => 'b',
        ['rel="icon" type="image/png"', 'rel="icon" type="image/svg+xml"'] => 'b',
        ['rel="icon" type="image/x-icon"', 'rel="icon" type="image/png"'] => 'b',
        ['rel="icon" type="image/gif"', 'rel="icon" type="image/vnd.microsoft.icon"'] => 'b',
        ['rel="icon" sizes="32x32"', 'rel="icon" sizes="any"'] => 'b',
        ['rel="icon" sizes="32x32"', 'rel="icon" sizes="64x64 16x16"'] => 'b',
        ['rel="apple-touch-icon" type="image/png"', 'rel="shortcut icon"'] => 'a',
        ['rel="icon" sizes="4096x4096"', 'rel="icon" sizes="9000x9000"'] => 'a',
        ['rel="icon"', 'rel="icon"'] => 'a',
        ['rel="icon" type="image/png"', 'rel="icon" type=" IMAGE/SVG+XML "'] => 'b',
        ['rel="icon" sizes="32x32"', 'rel="icon" sizes="ANY"'] => 'b',
        ['rel="mask-icon"', 'rel="Apple-Touch-Icon Foo"'] => 'b'
      }.each do |(first, second), expected|
        it "picks #{expected} from #{first} then #{second}" do
          expect(icon_of.call(%(<link #{first} href="/a">), %(<link #{second} href="/b">))).to eq(expected)
        end
      end

      it 'reads the format from the file extension without a type', :aggregate_failures do
        expect(icon_of.call('<link rel="icon" href="/a.png">', '<link rel="icon" href="/b.svg">')).to eq('b.svg')
        expect(icon_of.call('<link rel="icon" href="/a.ico">', '<link rel="icon" href="/b.png">')).to eq('b.png')
        expect(icon_of.call('<link rel="icon" href="/a.gif">', '<link rel="icon" href="/b.ICO">')).to eq('b.ICO')
      end

      it 'skips mask-icon, apple-touch-icon below a typed icon, and never guesses /favicon.ico', :aggregate_failures do
        expect(icon_of.call('<link rel="mask-icon" href="/mask.svg">')).to be_nil
        expect(icon_of.call('<link rel="apple-touch-icon" href="/apple.svg">', '<link rel="icon" href="/b">'))
          .to eq('b')
        expect(icon_of.call('<link rel="apple-touch-icon-precomposed" href="/apple.png">')).to eq('apple.png')
        expect(icon_of.call).to be_nil
      end
    end
  end

  describe '#last_build_date' do
    context 'with a last-modified header' do
      it 'parses the header into a Time' do
        expect(instance.last_build_date).to eq(Time.httpdate('Tue, 01 Jan 2019 00:00:00 GMT'))
      end
    end

    context 'without a last-modified header' do
      let(:headers) do
        {
          'content-type' => 'text/html',
          'cache-control' => 'max-age=120, private, must-revalidate'
        }
      end

      it 'defaults to Time.now' do
        Timecop.freeze(Time.now) do
          expect(instance.last_build_date).to eq Time.now
        end
      end
    end
  end

  describe 'last_build_date normalization' do
    let(:built) do
      lambda do |last_build_date|
        described_class.new(
          title: 't', url: 'https://example.com', description: 'd', language: 'en', ttl: 60,
          last_build_date:, image: nil, author: nil
        )
      end
    end

    # rubocop:disable-next RSpec/ExampleLength -- Time, HTTP-date, subclasses, and rejection
    it 'accepts a Time or HTTP-date and rejects anything else', :aggregate_failures do
      stamp = Class.new(Time).allocate
      http_date = 'Tue, 01 Jan 2019 00:00:00 GMT'
      string_subclass = Class.new(String).new(http_date)

      expect(built.call(stamp).last_build_date).to equal(stamp)
      expect(built.call(http_date).last_build_date).to eq(Time.httpdate(http_date))
      expect(built.call(string_subclass).last_build_date).to eq(Time.httpdate(http_date))
      expect do
        built.call(1)
      end.to raise_error(Html2rss::InvalidOption, 'last_build_date must be a Time or HTTP-date String')
    end
  end

  describe '#ttl' do
    context 'with a cache-control header' do
      it 'extracts the ttl' do
        expect(instance.ttl).to eq(2)
      end
    end

    context 'without a cache-control header' do
      let(:headers) { { 'content-type' => 'text/html' } }

      it 'defaults to 360 minutes' do
        expect(instance.ttl).to eq(360)
      end
    end

    it_behaves_like 'returns overridden value', :ttl, :ttl, 60
  end

  describe '#author' do
    it_behaves_like 'falls back to meta content', :author, 'author', 'John Doe'
    it_behaves_like 'returns overridden value', :author, :author, 'Jane Doe'

    context 'without html_response' do
      let(:body) { '' }
      let(:headers) { { 'content-type' => 'application/json' } }

      it 'returns nil' do
        expect(instance.author).to be_nil
      end
    end

    context 'with a followed native feed' do
      let(:body) { build_html_with_meta.call(name: 'author', content: 'Hosting Platform Inc') }
      let(:feed) { Html2rss::Syndication::ChannelFacts.new(author: 'Show Host') }
      let(:with_feed) { ->(overrides) { described_class.from_response(response, overrides:, feed:).author } }

      it 'prefers the config author, then the feed author, then the page meta author', :aggregate_failures do
        expect(with_feed.call({ author: 'Config Author' })).to eq('Config Author')
        expect(with_feed.call({})).to eq('Show Host')
        expect(described_class.from_response(response, feed: Html2rss::Syndication::ChannelFacts.new).author)
          .to eq('Hosting Platform Inc')
      end
    end

    context 'with page author candidates' do
      let(:head) do
        ['<meta name="DC.creator" content="Dublin Core">', '<meta name="author" content="Meta">',
         '<meta property="og:site_name" content="Site Name">']
      end
      let(:author_of) { ->(head, body = []) { channel_for.call(page.call(head:, body:)).author } }

      it 'prefers a[rel=author], dc.creator, meta author, then the site name', :aggregate_failures do
        expect(author_of.call(head, ['<a rel="author me" href="/me"> Linked  Author </a>'])).to eq('Linked Author')
        expect((0..3).map { author_of.call(head.drop(_1)) }).to eq(['Dublin Core', 'Meta', 'Site Name', nil])
      end

      it 'skips URL values and values over 128 characters', :aggregate_failures do
        expect(author_of.call(['<meta name="author" content="https://example.com/me">', head.last])).to eq('Site Name')
        expect(author_of.call(['<meta name="dc.creator" content="www.example.com">', head[1]])).to eq('Meta')
        expect(author_of.call([head[1]], ["<a rel=\"author\">#{'x' * 129}</a>"])).to eq('Meta')
        expect(author_of.call([], ["<a rel=\"author\">#{'x' * 128}</a>"])).to eq('x' * 128)
        expect(author_of.call([], ['<a rel="author"><img></a>', '<a rel="author">Second</a>'])).to eq('Second')
      end

      it 'skips a site name or meta author that is a bare host, in any case', :aggregate_failures do
        expect(author_of.call(['<meta property="og:site_name" content="www.example.com">'])).to be_nil
        expect(author_of.call(['<meta name="author" content="WWW.EXAMPLE.COM">', head.last])).to eq('Site Name')
      end

      it 'reads a[rel=author] only when every byline names the same author', :aggregate_failures do
        same = ['<a rel="author">Ada</a>', '<a rel="author"> Ada </a>']
        expect(author_of.call([head[1]], same)).to eq('Ada')
        expect(author_of.call([head[1]], ['<a rel="author">Ada</a>', '<a rel="author">Grace</a>'])).to eq('Meta')
      end
    end
  end

  describe '#categories and #explicit' do
    it 'are unstated without a followed native feed', :aggregate_failures do
      expect(instance.categories).to eq([])
      expect(instance.explicit).to be_nil
    end

    it 'carry what the followed native feed states', :aggregate_failures do
      feed = Html2rss::Syndication::ChannelFacts.new(categories: [%w[Arts Books]], explicit: false)
      channel = described_class.from_response(response, feed:)

      expect(channel.categories).to eq([%w[Arts Books]])
      expect(channel.explicit).to be(false)
    end
  end

  describe 'immutability' do
    # rubocop:disable-next RSpec/ExampleLength -- freeze + Url normalize + caller isolation
    it 'freezes retained strings and resists caller mutation of override image input', :aggregate_failures do
      image = +'https://example.com/override.jpg'
      channel = described_class.from_response(response, overrides: { title: +'Mutable', image: })

      expect(channel.title).to be_frozen
      expect(channel.categories).to be_frozen
      expect(channel.with(categories: [[+'Arts']]).categories.first.first).to be_frozen
      expect(channel.image).to be_a(Html2rss::Url)
      expect(channel.last_build_date).to be_a(Time)
      expect { channel.title << 'X' }.to raise_error(FrozenError)

      image.replace('https://evil.example/x.jpg')
      expect(channel.image.to_s).to eq('https://example.com/override.jpg')
    end

    # rubocop:disable-next RSpec/ExampleLength -- Marshal round-trip freeze contract
    it 're-freezes nested state after Marshal.round-trip', :aggregate_failures do
      feed = Html2rss::Syndication::ChannelFacts.new(categories: [%w[Arts Books]], explicit: true)
      channel = described_class.from_response(response, overrides: { title: 'Cached', language: 'en' }, feed:)
                               .with(image: 'https://example.com/i.jpg', icon: 'https://example.com/icon.svg')
      restored = Marshal.load(Marshal.dump(channel))

      expect(restored).to eq(channel)
      expect(restored).to be_frozen
      expect(restored.title).to be_frozen
      expect(restored.categories.first).to be_frozen
      expect(restored.last_build_date).to be_a(Time)
      expect { restored.title << 'X' }.to raise_error(FrozenError)
    end
  end
end
# rubocop:enable RSpec/MultipleMemoizedHelpers
