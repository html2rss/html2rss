# frozen_string_literal: true

RSpec.describe Html2rss::Selectors::PostProcessors::SanitizeHtml do
  it { expect(described_class).to be < Html2rss::Selectors::PostProcessors::Base }

  describe '#call' do
    subject { described_class.new(html, context).call }

    let(:channel) do
      { title: 'Example: questions', url: 'https://example.com/questions' }
    end
    let(:context) { Html2rss::Selectors::StepEnv.new(base_url: channel[:url], step_config: {}) }

    let(:sanitized_html) do
      <<~HTML
        Breaking news: I'm a deprecated tag
        <div>
          <a href="https://example.com/lol.gif" rel="nofollow noopener noreferrer" target="_blank"><img src="https://example.com/lol.gif" alt="An animal looking cute" referrerpolicy="no-referrer" crossorigin="anonymous" loading="lazy" decoding="async"></a>
          <a href="http://example.com/" title="foo" rel="nofollow noopener noreferrer" target="_blank">example.com</a> <a href="https://example.com/article-123" rel="nofollow noopener noreferrer" target="_blank">Click here!</a>
        </div>
      HTML
    end
    let(:html) do
      <<~HTML
        <html lang="en">
          <body>
            <script src="http://evil.example/miner.js"></script>
            <script>alert('lol')</script>
            <marquee>Breaking news: I'm a deprecated tag</marquee>
            <iframe hidden src="http://miner.example"></iframe>
            <div>
              <img src='/lol.gif' id="funnypic" alt="An animal looking cute">
              </html>
              <a href="http://example.com" class="link" title="foo" style="color: red">example.com</a>
              <a href="/article-123">Click here!</a>
            </div>
          </body>
        </html>
      HTML
    end

    it do
      result = Nokogiri::HTML5.fragment(subject).to_html.chomp.gsub(/\s+/, ' ')
      expected_html = Nokogiri::HTML5.fragment(sanitized_html).to_html.chomp.gsub(/\s+/, ' ')

      expect(result).to eq(expected_html)
    end
  end

  describe '.call' do
    subject { described_class.call(html, 'http://example.com') }

    let(:html) { '<p>Hi <a href="/world">World!</a><script></script></p>' }
    let(:sanitized_html) do
      '<p>Hi <a href="http://example.com/world" rel="nofollow noopener noreferrer" target="_blank">World!</a></p>'
    end

    it 'returns the sanitized HTML' do
      expect(subject).to eq(sanitized_html)
    end

    it 'strips style tags and their CSS contents completely' do
      dirty = "<p>Before</p>\n<style>body { display: none; } p { color: red; }</style>\n<p>After</p>"
      expect(described_class.call(dirty, 'http://example.com')).to eq("<p>Before</p>\n\n<p>After</p>")
    end

    it 'strips inline style attributes' do
      dirty = '<p style="color: red; font-size: 20px;">Styled text</p>'
      expect(described_class.call(dirty, 'http://example.com')).to eq('<p>Styled text</p>')
    end

    {
      '<audio src="/a.mp3" autoplay onplay="x()"></audio>' =>
        '<audio src="http://example.com/a.mp3" referrerpolicy="no-referrer" crossorigin="anonymous" ' \
        'preload="none" controls="true"></audio>',
      '<video src="https://example.net/v.mp4" poster="/p"></video>' =>
        '<video src="https://example.net/v.mp4" referrerpolicy="no-referrer" crossorigin="anonymous" ' \
        'preload="none" playsinline="true" controls="true"></video>'
    }.each_pair do |dirty, clean|
      it "keeps #{dirty} with an absolute http(s) src and adds its safe defaults" do
        expect(described_class.call(dirty, 'http://example.com/list/')).to eq(clean)
      end
    end

    it 'keeps only http(s) and relative srcset candidates' do
      dirty = '<img src="/a.jpg" srcset="javascript:alert(1) 1x, /b.jpg 2x, data:image/png;base64,AAA 3x">'

      expect(described_class.call(dirty, 'https://example.com/')).to include('srcset="https://example.com/b.jpg 2x"')
    end

    it 'drops the srcset when no candidate is http(s) or relative' do
      dirty = '<img src="/a.jpg" srcset="javascript:alert(1) 1x, ftp://x.test/c.jpg 2x">'

      expect(described_class.call(dirty, 'https://example.com/')).not_to include('srcset')
    end

    it 'keeps playable source children with their type and drops the others' do
      dirty = '<video><source src="v.webm" type="video/webm"><source src="data:video/mp4;base64,AA"></video>'

      expect(described_class.call(dirty, 'https://example.com/list/')).to eq(
        '<video referrerpolicy="no-referrer" crossorigin="anonymous" preload="none" playsinline="true" ' \
        'controls="true"><source src="https://example.com/list/v.webm" type="video/webm"></video>'
      )
    end

    [
      '<audio></audio>', '<audio src=" "></audio>', '<audio src="javascript:alert(1)"></audio>',
      '<video src="data:video/mp4;base64,AA"></video>', '<video src="http://exa mple.com/v.mp4"></video>',
      '<video>Your browser cannot play this.</video>', '<video><source type="video/mp4"></video>',
      '<audio><source src="ftp://example.com/a.mp3"></audio>'
    ].each do |player|
      it "removes #{player}, a player without a playable src, keeping the text around it" do
        expect(described_class.call("<p>Text</p>#{player}", 'https://example.com/')).to eq('<p>Text</p>')
      end
    end

    it 'keeps only the allowlisted global attributes', :aggregate_failures do
      dirty = '<p dir="rtl" lang="en" title="t" alt="a" translate="no" data-x="1">x</p>'

      expect(described_class.call(dirty, 'http://example.com')).to eq(
        '<p dir="rtl" lang="en" title="t" alt="a" translate="no">x</p>'
      )
    end

    it 'keeps line breaks, collapses tabs and runs of spaces, and caps blank lines', :aggregate_failures do
      expect(described_class.call("<p>one\ntwo</p>", 'http://example.com')).to eq("<p>one\ntwo</p>")
      expect(described_class.call("<p>a\t\t b</p>", 'http://example.com')).to eq('<p>a b</p>')
      expect(described_class.call("<p>a</p>\n\n\n<p>b</p>", 'http://example.com')).to eq("<p>a</p>\n\n<p>b</p>")
    end

    it 'keeps text that spells the old newline placeholder' do
      expect(described_class.call('a __NEWLINE_PLACEHOLDER__ b',
                                  'http://example.com')).to eq('a __NEWLINE_PLACEHOLDER__ b')
    end

    it 'returns nil when only whitespace or removed content remains', :aggregate_failures do
      expect(described_class.call('   ', 'http://example.com')).to be_nil
      expect(described_class.call('<script>x</script>', 'http://example.com')).to be_nil
      expect(described_class.call('', 'http://example.com')).to be_nil
    end

    it 'returns the same result for a repeated call and a different result for another base url', :aggregate_failures do
      html = '<a href="/x">x</a>'
      expected = '<a href="http://a.example/x" rel="nofollow noopener noreferrer" target="_blank">x</a>'

      expect(described_class.call(html, 'http://a.example')).to eq(expected)
      expect(described_class.call(html, 'http://a.example')).to eq(expected)
      expect(described_class.call(html, 'http://b.example')).to include('http://b.example/x')
    end

    # Without anchors: an <img> inside <a><p> gets its own wrapping <a> (only the direct parent counts), and
    # a second parse splits those nested anchors apart.
    it 'is idempotent on any anchor-free tag soup', :property do
      forall(TextGenerators.html_soup(exclude: [TextGenerators::ANCHOR])) do |html|
        once = described_class.sanitize(html, 'http://example.com')
        expect(described_class.sanitize(once, 'http://example.com')).to eq(once)
      end
    end

    it 'never emits scripts, event handlers or the newline placeholder', :property do
      forbidden = /<script|<[^>]*\son\w+\s*=|__NEWLINE_PLACEHOLDER__/i
      forall(TextGenerators.html_soup(exclude: ['__NEWLINE_PLACEHOLDER__'])) do |html|
        expect(described_class.sanitize(html, 'http://example.com').to_s).not_to match(forbidden)
      end
    end

    it 'keeps the lines of plain text', :property do
      forall(TextGenerators.words) do |lines|
        expect(described_class.sanitize(lines.join("\n"), 'http://example.com')).to eq(lines.join("\n"))
      end
    end

    it 'treats the placeholder literal as text, not as a newline', :property do
      forall(TextGenerators.words) do |words|
        text = words.join(' __NEWLINE_PLACEHOLDER__ ')
        expect(described_class.sanitize(text, 'http://example.com')).to eq(text)
      end
    end

    context 'with html being nil' do
      let(:html) { nil }

      it 'returns nil' do
        expect(subject).to be_nil
      end
    end
  end

  describe 'noscript images and lazy attributes in descriptions', :aggregate_failures do
    def sanitize(html) = described_class.sanitize(html, Html2rss::Url.from_absolute('https://example.com/'))

    it 'shows the noscript image once in place of its placeholder' do # rubocop:disable RSpec/ExampleLength
      html = sanitize('<p><img src="data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==" ' \
                      'width="1" height="1" data-src="/ph.jpg">' \
                      '<noscript><img src="/real.jpg" width="600"></noscript></p>')
      images = Nokogiri::HTML5.fragment(html).css('img')
      expect(images.map { _1['src'] }).to eq(['https://example.com/real.jpg'])
      expect(images.first['width']).to eq('600')
      expect(images.first['height']).to be_nil
    end

    it 'unwraps through a sole wrapper and swaps srcset' do
      html = sanitize('<div><img src="p.gif" srcset="/p.gif 1x"></div><noscript>' \
                      '<img src="/r.jpg" srcset="/r2.jpg 2x"></noscript>')
      img = Nokogiri::HTML5.fragment(html).at('img')
      expect([img['src'], img['srcset']]).to eq(['https://example.com/r.jpg', 'https://example.com/r2.jpg 2x'])
    end

    it 'drops a noscript that has no placeholder, with its content, without hanging' do
      expect(sanitize('<p>a</p><noscript><img src="/r.jpg"> hi</noscript><p>b</p>')).to eq('<p>a</p><p>b</p>')
    end

    it 'leaves a lone image with no noscript alone' do
      html = sanitize('<img src="/a.jpg">')
      expect(Nokogiri::HTML5.fragment(html).css('img').map { _1['src'] }).to eq(['https://example.com/a.jpg'])
    end

    it 'takes an image-extension attribute only when src is missing or a placeholder' do
      html = sanitize('<img data-foo="/lazy.png"><img data-foo="/other.png" src="/real.jpg"><img data-foo="/x.pdf">')
      expect(Nokogiri::HTML5.fragment(html).css('img').filter_map { _1['src'] })
        .to eq(%w[https://example.com/lazy.png https://example.com/real.jpg])
    end
  end

  describe 'VALUE_TYPE' do
    let(:context) { Html2rss::Selectors::StepEnv.new(base_url: 'http://example.com', step_config: {}) }

    it 'does not raise when value is a String' do
      expect { described_class.new('some html', context) }.not_to raise_error
    end

    it 'raises when value is not a String' do
      expect do
        described_class.new(123, context)
      end.to raise_error(Html2rss::Selectors::PostProcessors::InvalidType)
    end
  end
end
