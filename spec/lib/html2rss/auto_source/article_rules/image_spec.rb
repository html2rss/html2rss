# frozen_string_literal: true

RSpec.describe Html2rss::AutoSource::ArticleRules::Image do
  describe '.remote_src?' do
    it 'rejects a document even when image_url? is the only check', :aggregate_failures do
      expect(described_class.remote_src?('/files/report.pdf')).to be(false)
      expect(described_class.remote_src?('/a.jpg')).to be(true)
    end

    it 'rejects fragments, about: and javascript: values in any case', :aggregate_failures do
      ['#', '#top', 'about:blank', 'ABOUT:blank', 'javascript:void(0)', ' JavaScript:void(0)'].each do |value|
        expect(described_class.remote_src?(value)).to be(false), value
      end
      expect(described_class.lazy_src({ 'data-src' => '#' }, '/real.jpg')).to eq('/real.jpg')
    end

    it 'accepts a URL and rejects blank or inline data sources', :aggregate_failures do
      expect(described_class.remote_src?('/posters/clip.jpg')).to be(true)
      expect(described_class.remote_src?('data:image/png;base64,AAAA')).to be(false)
      expect(described_class.remote_src?(" \t")).to be(false)
      expect(described_class.remote_src?(' /posters/clip.jpg')).to be(true)
      expect(described_class.remote_src?(nil)).to be(false)
    end
  end

  describe '.image_url?' do
    it 'accepts image or extensionless paths and rejects other extensions', :aggregate_failures do
      expect(described_class.image_url?('https://example.com/a.JPG?w=2')).to be(true)
      expect(described_class.image_url?('https://example.com/cdn/image/123')).to be(true)
      expect(described_class.image_url?('https://example.com/files/report.pdf')).to be(false)
      expect(described_class.image_url?('https://example.com/files/report.pdf?dl=1#p')).to be(false)
    end

    it 'reads only the path, trimmed', :aggregate_failures do
      expect(described_class.image_url?(' https://example.com/files/report.pdf#a.png')).to be(false)
      expect(described_class.image_url?('https://example.com/img?file=a.pdf')).to be(true)
      expect(described_class.image_url?('?a.pdf')).to be(true)
      expect(described_class.image_url?(nil)).to be(true)
      expect(described_class.image_url?('a.jpg ')).to be(true)
    end

    it 'accepts other image forms', :aggregate_failures do
      expect(described_class.image_url?('a.heic')).to be(true)
    end

    it 'accepts script-served and unknown extensions', :aggregate_failures do
      %w[/image.php?id=7 /thumb.aspx?w=300 /photo-1.5x /cdn/photo].each do |url|
        expect(described_class.image_url?("https://example.com#{url}")).to be(true)
      end
    end

    it 'rejects document, archive, audio and video types', :aggregate_failures do
      %w[a.pdf a.docx a.xlsx a.zip a.7z a.mp3 a.mp4 a.webm].each do |name|
        expect(described_class.image_url?("https://example.com/files/#{name}")).to be(false)
      end
    end

    it 'keeps a pdf out of every source', :aggregate_failures do
      expect(described_class.remote_src?('/files/report.pdf')).to be(false)
      expect(described_class.best_from_srcsets(['/files/report.pdf 800w'])).to be_nil
      expect(described_class.best_from_styles(["background:url('/files/report.pdf')"])).to be_nil
    end

    it 'ignores the case and trailing space of an extension', :aggregate_failures do
      expect(described_class.image_url?('https://example.com/REPORT.PDF')).to be(false)
      expect(described_class.image_url?('https://example.com/report.pdf ')).to be(false)
    end

    it 'ignores the case of a placeholder file name' do
      expect(described_class.image_url?('https://example.com/SPACER.GIF')).to be(false)
    end

    it 'rejects spacer, blank, 1x1, pixel and beacon files', :aggregate_failures do
      %w[spacer.gif blank.png pixel.gif beacon.gif 1x1.gif track-1x1.png clear.gif transparent.png
         tiny_spacer.gif a.beacon.gif].each do |name|
        expect(described_class.image_url?("https://example.com/i/#{name}?v=1")).to be(false), name
      end
    end

    it 'keeps photos whose size contains a 1x1 inside a longer number', :aggregate_failures do
      %w[photo-1921x1080.jpg img-201x113.jpg a-721x1.jpg 1x12.jpg].each do |name|
        expect(described_class.image_url?("https://example.com/i/#{name}")).to be(true), name
      end
    end

    it 'keeps photos that merely mention those words', :aggregate_failures do
      %w[pixel-9-review.jpg blank-slate.jpg spacers-and-more.jpg].each do |name|
        expect(described_class.image_url?("https://example.com/i/#{name}")).to be(true), name
      end
    end
  end

  describe '.best_from_srcsets' do
    it 'picks the largest width candidate and skips data URLs' do
      srcsets = [
        'data:image/jpeg;base64,abc 100w, https://example.com/a.jpg 200w, https://example.com/b.jpg 800w'
      ]
      expect(described_class.best_from_srcsets(srcsets)).to eq('https://example.com/b.jpg')
    end

    it 'takes the later candidate of equal size, across attributes too' do
      srcsets = ['https://example.com/a.webp 200w, https://example.com/b.jpg 200w', 'https://example.com/c.png 200w']

      expect(described_class.best_from_srcsets(srcsets)).to eq('https://example.com/c.png')
    end

    it 'skips oversized srcset attributes' do
      oversized = "#{'a' * (Html2rss::Html::Srcset::MAX_CHARS + 1)} 800w"
      expect(described_class.best_from_srcsets([oversized])).to be_nil
    end

    it 'keeps commas inside URL tokens' do
      srcsets = ['image,with,commas.jpg 256w, another,image,with,commas.jpg 1w']
      expect(described_class.best_from_srcsets(srcsets)).to eq('image,with,commas.jpg')
    end

    it 'handles candidates joined by comma without spaces' do
      srcsets = ['https://example.com/a.jpg 88w,https://example.com/b.jpg 175w']
      expect(described_class.best_from_srcsets(srcsets)).to eq('https://example.com/b.jpg')
    end

    it 'tolerates input that ends inside each token kind', :aggregate_failures do
      expect(described_class.best_from_srcsets(['', ' , ', 'a.jpg 100'])).to be_nil
      expect(described_class.best_from_srcsets(['a.jpg', 'a.jpg '])).to eq('a.jpg')
      expect(described_class.best_from_srcsets(['a.jpg 100w'])).to eq('a.jpg')
      expect(described_class.best_from_srcsets(['a.jpg 100h'])).to be_nil
    end

    it 'sizes a width that is followed by a height' do
      expect(described_class.best_from_srcsets(['/a.jpg 100w 50h, /b.jpg 10w'])).to eq('/a.jpg')
    end

    it 'sizes only whole-number widths and heights', :aggregate_failures do
      expect(described_class.best_from_srcsets(['a.jpg 1.5w', 'b.jpg 2x'])).to eq('b.jpg')
      expect(described_class.best_from_srcsets(['a.jpg 1.5w, b.jpg 10w'])).to eq('b.jpg')
    end

    it 'skips invalid candidates and continues with the next one', :aggregate_failures do
      expect(described_class.best_from_srcsets(['junk 12x, ok.jpg 5w'])).to eq('ok.jpg')
      expect(described_class.best_from_srcsets(['nodescriptor, ok.jpg 5w'])).to eq('ok.jpg')
      expect(described_class.best_from_srcsets(["a.jpg\t1w,\nb.jpg\r\f2w"])).to eq('b.jpg')
    end

    it 'rejects descriptors without digits or with another unit', :aggregate_failures do
      expect(described_class.best_from_srcsets(['a.jpg w, b.jpg 2q'])).to be_nil
      expect(described_class.best_from_srcsets(['a.jpg 0w'])).to be_nil
    end

    it 'reads descriptors as decimal and resumes right after the unit', :aggregate_failures do
      expect(described_class.best_from_srcsets(['a.jpg 010w, b.jpg 9w'])).to eq('a.jpg')
      expect(described_class.best_from_srcsets(['a.jpg 1w b.jpg 2w, c.jpg 1w'])).to eq('c.jpg')
    end

    it 'keeps multibyte URLs intact with byte-based offsets' do
      srcsets = ['https://example.com/bild-ü.jpg 200w, https://example.com/日本語/ä😀.jpg 800w']
      expect(described_class.best_from_srcsets(srcsets)).to eq('https://example.com/日本語/ä😀.jpg')
    end

    it 'parses descriptors that follow multibyte URLs' do
      srcsets = ['/é.jpg 900w, /a.jpg 100w']
      expect(described_class.best_from_srcsets(srcsets)).to eq('/é.jpg')
    end

    it 'accepts a string or nil' do
      expect([described_class.best_from_srcsets('/a.jpg 2x'),
              described_class.best_from_srcsets(nil)]).to eq(['/a.jpg', nil])
    end
  end

  describe '.best_from_styles' do
    it 'returns the longest non-data background url' do # rubocop:disable RSpec/ExampleLength
      styles = [
        'background: url(data:image/png;base64,xx);',
        'background-image: url("short.jpg");',
        "background: url('/path/to/longer-image.jpg');"
      ]
      expect(described_class.best_from_styles(styles)).to eq('/path/to/longer-image.jpg')
    end

    it 'skips oversized style attributes' do
      oversized = "background: url('#{'x' * (described_class::MAX_ATTR_CHARS + 1)}');"
      expect(described_class.best_from_styles([oversized])).to be_nil
    end
  end

  describe 'image carrying nodes' do
    let(:node) { hold_document(document_for(html)).root.find { _1.name == tag } }
    let(:tag) { :div }

    context 'with an img of a fetchable src' do
      let(:html) { '<html><body><img src="/a.jpg"></body></html>' }
      let(:tag) { :img }

      it 'carries the src', :aggregate_failures do
        expect(described_class.src_of(node)).to eq('/a.jpg')
        expect(described_class.carrier?(node)).to be(true)
      end
    end

    context 'with an img of an inline data src' do
      let(:html) { '<html><body><img src="data:image/png;base64,AAAA"></body></html>' }
      let(:tag) { :img }

      it 'carries nothing', :aggregate_failures do
        expect(described_class.src_of(node)).to be_nil
        expect(described_class.carrier?(node)).to be(false)
      end
    end

    context 'with a non-img node of a src' do
      let(:html) { '<html><body><div src="/a.jpg"></div></body></html>' }

      it 'does not read the src', :aggregate_failures do
        expect(described_class.src_of(node)).to be_nil
        expect(described_class.carrier?(node)).to be(false)
      end
    end

    context 'with a video poster' do
      let(:html) { '<html><body><video poster="/p.jpg"></video></body></html>' }
      let(:tag) { :video }

      it 'carries the poster', :aggregate_failures do
        expect(described_class.poster_of(node)).to eq('/p.jpg')
        expect(described_class.carrier?(node)).to be(true)
      end
    end

    context 'with a video of an inline data poster' do
      let(:html) { '<html><body><video poster="data:image/png;base64,AAAA"></video></body></html>' }
      let(:tag) { :video }

      it 'carries nothing', :aggregate_failures do
        expect(described_class.poster_of(node)).to be_nil
        expect(described_class.carrier?(node)).to be(false)
      end
    end

    context 'with a poster on a non-video node' do
      let(:html) { '<html><body><div poster="/p.jpg"></div></body></html>' }

      it 'does not read the poster', :aggregate_failures do
        expect(described_class.poster_of(node)).to be_nil
        expect(described_class.carrier?(node)).to be(false)
      end
    end

    context 'with a video without a poster' do
      let(:html) { '<html><body><video></video></body></html>' }
      let(:tag) { :video }

      it 'carries nothing' do
        expect(described_class.carrier?(node)).to be(false)
      end
    end

    context 'with a style holding a url' do
      let(:html) { '<html><body><div style="background: url(/bg.jpg)"></div></body></html>' }

      it 'carries the style', :aggregate_failures do
        expect(described_class.style_of(node)).to eq('background: url(/bg.jpg)')
        expect(described_class.carrier?(node)).to be(true)
      end
    end

    context 'with a style without a url' do
      let(:html) { '<html><body><div style="color: red"></div></body></html>' }

      it 'carries nothing', :aggregate_failures do
        expect(described_class.style_of(node)).to be_nil
        expect(described_class.carrier?(node)).to be(false)
      end
    end

    context 'with a srcset' do
      let(:html) { '<html><body><source srcset="/x.jpg 800w"></body></html>' }
      let(:tag) { :source }

      it 'carries the srcset' do
        expect(described_class.carrier?(node)).to be(true)
      end
    end
  end

  describe '.from_card' do
    let(:card) do
      lambda do |html|
        document_for("<html><body><article>#{html}</article></body></html>").root.find { _1.name == :article }
      end
    end

    it 'prefers srcset over img src, then style, then a video poster', :aggregate_failures do
      expect(described_class.from_card(card.call('<img src="/a.jpg" srcset="/b.jpg 2w"><video poster="/p.jpg">')))
        .to eq('/b.jpg')
      expect(described_class.from_card(card.call('<video poster="/p.jpg"></video><img src="/a.jpg">'))).to eq('/a.jpg')
    end

    it 'falls back to a style url, a video poster, then nil', :aggregate_failures do
      html = '<b></b><i style="background:url(/s.jpg)"></i><video poster="/p.jpg">'
      expect(described_class.from_card(card.call(html))).to eq('/s.jpg')
      expect(described_class.from_card(card.call('<video poster="/p.jpg"></video>'))).to eq('/p.jpg')
      expect(described_class.from_card(card.call('<p>none</p>'))).to be_nil
    end
  end

  describe '.lazy_src', :aggregate_failures do
    it 'trims lazy values' do
      expect(described_class.lazy_src({ 'data-src' => " /real.jpg \n" }, nil)).to eq('/real.jpg')
      expect(described_class.lazy_src({}, " /real.jpg \n")).to eq('/real.jpg')
      expect(described_class.lazy_src({}, nil)).to be_nil
    end

    def lazy(attrs, src = nil) = described_class.lazy_src(attrs, src)

    it 'reads data-src, data-lazy-src, data-original, data-srcset, then src, in that order', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      all = { 'data-src' => '/1.jpg', 'data-lazy-src' => '/2.jpg', 'data-original' => '/3.jpg',
              'data-srcset' => '/4.jpg 2x' }
      expect(lazy(all, '/5.jpg')).to eq('/1.jpg')
      expect(lazy(all.except('data-src'), '/5.jpg')).to eq('/2.jpg')
      expect(lazy(all.slice('data-original', 'data-srcset'), '/5.jpg')).to eq('/3.jpg')
      expect(lazy(all.slice('data-srcset'), '/5.jpg')).to eq('/4.jpg')
      expect(lazy({}, '/5.jpg')).to eq('/5.jpg')
    end

    it 'lets a placeholder lose to a real source', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      gif = 'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7'
      expect(lazy({ 'data-src' => '/real.jpg' }, gif)).to eq('/real.jpg')
      expect(lazy({ 'data-src' => '/real.jpg' }, '/img/spacer.gif')).to eq('/real.jpg')
      expect(lazy({ 'data-src' => ' ' }, '/real.jpg')).to eq('/real.jpg')
      expect(lazy({ 'data-src' => '/img/1x1.png' }, '/real.jpg')).to eq('/real.jpg')
      expect(lazy({}, gif)).to be_nil
      expect(lazy({}, '/img/blank.gif')).to be_nil
    end
  end

  describe '.plausible_size?', :aggregate_failures do
    def plausible?(size, **)
      described_class.plausible_size?(document_for(
        "<html><body><article><img src=\"/a.jpg\" #{size}></article></body></html>"
      ).root.find(&:image?), **)
    end

    it 'judges only a size that declares both dimensions as positive numbers' do
      ['', 'width="1"', 'height="1"', 'width="0" height="0"', 'width="auto" height="auto"',
       'width="50%" height="1"'].each { |size| expect(plausible?(size)).to be(true), size.inspect }
    end

    it 'rejects a single pixel unless told it describes a placeholder' do
      expect(plausible?('width="1" height="1"')).to be(false)
      expect(plausible?('width="1" height="1"', single_pixel: false)).to be(true)
      expect(plausible?('width="2" height="1"')).to be(true)
      expect(plausible?('width="1" height="2"')).to be(true)
    end

    it 'bounds the aspect ratio at 0.1 and 10, however the pixel check is set', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      [true, false].each do |flag|
        expect(plausible?('width="100" height="10"', single_pixel: flag)).to be(true)
        expect(plausible?('width="10" height="100"', single_pixel: flag)).to be(true)
        expect(plausible?('width="101" height="10"', single_pixel: flag)).to be(false)
        expect(plausible?('width="10" height="101"', single_pixel: flag)).to be(false)
      end
    end
  end

  describe '.src_of', :aggregate_failures do
    def nodes(html) = document_for("<html><body><article>#{html}</article></body></html>").root
    def src(html) = described_class.src_of(nodes(html).find(&:image?))

    it 'gives a real src, unless its declared size is implausible' do
      expect(src('<img src="/a.jpg">')).to eq('/a.jpg')
      expect(src('<img src="/a.jpg" width="1" height="1">')).to be_nil
      expect(src('<img src=" /a.jpg " width="1" height="1">')).to be_nil
    end

    it 'gives a lazy source whatever size the placeholder declares' do
      expect(src('<img src="/spacer.gif" width="1" height="1" data-src="/b.jpg">')).to eq('/b.jpg')
      expect(src('<img width="1" height="1" data-x="/c.jpg">')).to eq('/c.jpg')
    end

    it 'still applies the aspect-ratio bound to a lazy source, with a spacer src or a real one' do
      expect(src('<img src="/spacer.gif" width="1000" height="4" data-src="/divider.png">')).to be_nil
      expect(src('<img src="/a.jpg" width="1000" height="4" data-src="/divider.png">')).to be_nil
      expect(src('<img src="/spacer.gif" width="1000" height="4" data-x="/divider.png">')).to be_nil
      expect(src('<img src="/spacer.gif" width="1000" height="1" data-src="/divider.png">')).to be_nil
      expect(src('<img src="/spacer.gif" width="400" height="300" data-src="/b.jpg">')).to eq('/b.jpg')
    end

    it 'gives nothing without a fetchable source, and for a node that is no image' do
      expect(src('<img src="/spacer.gif" data-src="/doc.pdf">')).to be_nil
      expect(src('<img>')).to be_nil
      expect(described_class.src_of(nodes('<p>x</p>').find { _1.name == :p })).to be_nil
    end
  end

  describe '.lazy_src any-attribute images (Readability _fixLazyImages)', :aggregate_failures do
    def lazy(attrs, src = nil) = described_class.lazy_src(attrs, src)

    it 'takes an image-extension attribute value when src is missing or a placeholder' do
      expect(lazy({ 'data-foo' => ' /a.PNG?w=3 ' })).to eq('/a.PNG?w=3')
      expect(lazy({ 'data-foo' => '/a.avif' }, '/img/spacer.gif')).to eq('/a.avif')
      expect(lazy({ 'data-foo' => '/a.gif' },
                  'data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==')).to eq('/a.gif')
      %w[jpg jpeg png webp gif avif].each { |ext| expect(lazy({ 'data-x' => "/p.#{ext}" })).to eq("/p.#{ext}") }
    end

    it 'takes the best candidate of a srcset-shaped value' do
      expect(lazy({ 'data-sources' => '/s.jpg 320w, /l.jpg 800w' })).to eq('/l.jpg')
    end

    it 'never replaces a real src, and a lazy class changes nothing' do
      expect(lazy({ 'data-foo' => '/a.png', 'class' => 'lazy lazyload' }, '/real.jpg')).to eq('/real.jpg')
      expect(lazy({ 'class' => 'lazy' })).to be_nil
      expect(lazy({ 'class' => 'lazy' }, '/img/spacer.gif')).to be_nil
    end

    it 'reads only data-* attributes' do
      %w[title id aria-label href on-load class alt longdesc].each do |name|
        expect(lazy({ name => '/a.png' })).to be_nil, name
      end
      expect(lazy({ 'DATA-Foo' => '/a.png' })).to eq('/a.png')
    end

    it 'skips tracking attribute names' do
      %w[data-track-src data-pixel data-beacon-url data-analytics data-Tracking-img].each do |name|
        expect(lazy({ name => '/a.png' })).to be_nil, name
      end
    end

    it 'takes only http(s) or relative values with a slash' do # rubocop:disable RSpec/ExampleLength
      %w[https://x.test/a.png HTTP://x.test/a.png //x.test/a.png /a.png a/b.png ./a.png ../a.png /d:x/a.png
         d/a:b.png].each do |value|
        expect(lazy({ 'data-foo' => value })).to eq(value), value
      end
      %w[IMG_001.jpg a.png ftp://x.test/a.png mailto:a@x.test/a.png blob:https://x.test/a.png file:///a.png
         javascript:/a.png ?x/a.jpg #/a.jpg a:b/c.png].each do |value|
        expect(lazy({ 'data-foo' => value })).to be_nil,
                                                 value
      end
    end

    it 'applies the same rules to each srcset candidate' do
      expect(lazy({ 'data-foo' => '/a.png 1x, ftp://x.test/b.png 2x' })).to be_nil
      expect(lazy({ 'data-foo' => '/a.png 1x, b.png 2x' })).to be_nil
    end

    it 'ignores values that are no image URL', :aggregate_failures do
      [
        '/report.pdf', '/page.html', '/a', '/a.jpgx', 'see a.jpg here', '/a.jpg /b.png', '/a.jpg, /b.png',
        '/a.jpg 1x, /b.html 2x',
        '#a.jpg', 'data:image/png;base64,AAAA.png', '/img/1x1.png', '/img/blank.gif', '/a.svg', '/a.bmp', ''
      ].each { |value| expect(lazy({ 'data-foo' => value })).to be_nil, value }
    end

    it 'skips attributes without a value' do
      expect(lazy({ 'data-foo' => nil, 'data-bar' => '/a.png' })).to eq('/a.png')
    end

    it 'never reads src, srcset or alt as a lazy attribute' do
      expect(lazy({ 'alt' => 'performance.jpg', 'srcset' => '/a.jpg 2x' }, '/b.jpg')).to eq('/b.jpg')
      expect(lazy({ 'alt' => 'performance.jpg', 'srcset' => '/a.jpg 2x' })).to be_nil
    end

    it 'prefers named lazy attributes over an unnamed one' do
      expect(lazy({ 'data-foo' => '/a.png', 'data-src' => '/n.jpg' })).to eq('/n.jpg')
    end

    it 'reads a Nokogiri node and finds the first match in document order' do
      img = Nokogiri::HTML5.fragment('<img src="spacer.gif" data-b="/b.png" data-c="/c.png">').at('img')
      expect(lazy(img, img['src'])).to eq('/b.png')
    end

    it 'skips values over the attribute size limit' do
      expect(lazy({ 'data-x' => "/#{'a' * 5_000}.jpg" })).to be_nil
    end

    it 'scans hostile values in linear time' do # rubocop:disable RSpec/ExampleLength
      cpu = -> { Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) }
      time_of = lambda { |value|
        started = cpu.call
        20.times { lazy({ 'data-foo' => value }) }
        cpu.call - started
      }
      [->(n) { "/a.jpg#{' ' * n}1x" }, ->(n) { ('/a.jpg 1x, ' * n)[0, n] }, ->(n) { "/#{'.' * n}jpg" }].each do |gen|
        small = time_of.call(gen.call(300))
        large = time_of.call(gen.call(3_000))
        expect(large).to be < [small * 20, 0.25].max
      end
    end

    describe 'Readability test pages (trimmed, Apache-2.0)' do
      def images(name)
        file = File.join(__dir__, '../../../../fixtures/auto_source/readability_lazy_images', "#{name}.html")
        Nokogiri::HTML5(File.read(file)).css('img')
      end

      it 'lazy-image-3: reads data-src and never alt' do # rubocop:disable RSpec/ExampleLength
        expect(images('lazy-image-3').map { lazy(_1, _1['src']) }).to eq(
          %w[0579d17015b145a88dd93992c6447d7d~tplv-k3u1fbpfcp-watermark.jpg
             0579d17015b145a88dd93992c6447d7d~tplv-k3u1fbpfcp-watermark.png].map do |file|
               "https://p3-juejin.byteimg.com/tos-cn-i-k3u1fbpfcp/#{file}"
             end
        )
      end

      it 'lazy-image-2: a base64 placeholder yields the widest data-srcset, then the unnamed srcset attribute' do
        expect(images('lazy-image-2').map { lazy(_1, _1['src']) }.map { File.basename(_1) }).to eq(
          %w[gpf2pi3edjf1zumpctbg.jpg m282rxfjd2sdgpvusqco.jpg]
        )
        expect(lazy(images('lazy-image-2').last, images('lazy-image-2').last['src'])).to include('w_800')
      end
    end
  end

  describe 'density candidates' do
    it 'picks the highest pixel density when no candidate has a width', :aggregate_failures do
      expect(described_class.best_from_srcsets(['/a.jpg, /b.jpg 2x, /c.jpg 1.5x'])).to eq('/b.jpg')
      expect(described_class.best_from_srcsets(['/a.jpg 1x'])).to eq('/a.jpg')
    end

    it 'keeps a good candidate beside a bad one' do
      expect(described_class.best_from_srcsets(['/a.jpg 1x 2x, /b.jpg 1x, /c.jpg zz'])).to eq('/b.jpg')
    end
  end

  describe '.plausible_size?' do
    def img(attrs) = document_for("<html><body><article><img #{attrs}></article></body></html>").root.find(&:image?)

    it 'rejects a declared single pixel and ratios outside 0.1 to 10', :aggregate_failures do
      expect(described_class.src_of(img('src="/a.jpg" width="1" height="1"'))).to be_nil
      expect(described_class.src_of(img('src="/a.jpg" width="1000" height="90"'))).to be_nil
      expect(described_class.src_of(img('src="/a.jpg" width="10" height="500"'))).to be_nil
    end

    it 'accepts the ratio bounds and undeclared or non-numeric sizes', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      expect(described_class.src_of(img('src="/a.jpg" width="1000" height="100"'))).to eq('/a.jpg')
      expect(described_class.src_of(img('src="/a.jpg" width="100" height="1000"'))).to eq('/a.jpg')
      expect(described_class.src_of(img('src="/a.jpg" width="100"'))).to eq('/a.jpg')
      expect(described_class.src_of(img('src="/a.jpg" width="100%" height="auto"'))).to eq('/a.jpg')
      expect(described_class.src_of(img('src="/a.jpg" width="640px" height="480px"'))).to eq('/a.jpg')
      expect(described_class.src_of(img('src="/a.jpg" width="0" height="0"'))).to eq('/a.jpg')
    end

    it 'ignores a zero width and trims a px size', :aggregate_failures do
      expect(described_class.src_of(img('src="/a.jpg" width="0" height="100"'))).to eq('/a.jpg')
      expect(described_class.src_of(img('src="/a.jpg" width="100" height="0"'))).to eq('/a.jpg')
      expect(described_class.src_of(img('src="/a.jpg" width="1000px " height="90px "'))).to be_nil
    end

    it 'rejects a declared single pixel but not a larger side', :aggregate_failures do
      expect(described_class.src_of(img('src="/a.jpg" width="1" height="1"'))).to be_nil
      %w[1x2 2x1 2x2 5x5].each do |size|
        width, height = size.split('x')
        expect(described_class.src_of(img(%(src="/a.jpg" width="#{width}" height="#{height}")))).to eq('/a.jpg'), size
      end
    end

    it 'reads at most nine digits, in decimal', :aggregate_failures do
      expect(described_class.src_of(img('src="/a.jpg" width="100000000" height="1"'))).to be_nil
      expect(described_class.src_of(img('src="/a.jpg" width="1000000000" height="1"'))).to eq('/a.jpg')
      expect(described_class.src_of(img('src="/a.jpg" width="0x64" height="1"'))).to eq('/a.jpg')
    end

    it 'judges a lone height and a px size', :aggregate_failures do
      expect(described_class.src_of(img('src="/a.jpg" height="500"'))).to eq('/a.jpg')
      expect(described_class.src_of(img('src="/a.jpg" width="1000px" height="90px"'))).to be_nil
    end
  end

  describe '.src_of' do
    def img(attrs) = document_for("<html><body><article><img #{attrs}></article></body></html>").root.find(&:image?)

    it 'reads no source from a beacon image' do
      expect(described_class.src_of(img('src="/a.jpg" width="1" height="1"'))).to be_nil
    end

    it 'trims the src' do
      expect(described_class.src_of(img('src=" /a.jpg "'))).to eq('/a.jpg')
    end

    it 'reads no source from a non-image node' do
      div = document_for('<html><body><article><div src="/a.jpg"></div></article></body></html>').root.find do |node|
        node.name == :div
      end

      expect(described_class.src_of(div)).to be_nil
    end

    it 'reads a lazy image source from the node' do
      expect(described_class.src_of(img('src="data:image/gif;base64,R0lG" data-src="/real.jpg"'))).to eq('/real.jpg')
    end
  end

  describe '.from_card with lazy images' do
    def card(html)
      document_for("<html><body><article>#{html}</article></body></html>").root.find { _1.name == :article }
    end

    it 'makes no image carrier of a placeholder with only a title, alt or href', :aggregate_failures do
      html = '<img src="/spacer.gif" title="x/y.jpg" alt="y/z.png" href="/h.jpg">'
      node = card(html).find(&:image?)
      expect(described_class.carrier?(node)).to be(false)
      expect(described_class.from_card(card(html))).to be_nil
      expect(described_class.from_card(card('<img src="/spacer.gif" data-big="/a.jpg">'))).to eq('/a.jpg')
    end

    it 'does not let a placeholder size reject a lazy source, but still rejects a real src', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      expect(described_class.from_card(card('<img src="/spacer.gif" width="1" height="1" data-lazy="/img/a.jpg">')))
        .to eq('/img/a.jpg')
      expect(described_class.from_card(card('<img src="/spacer.gif" width="1" height="1" data-src="/b.jpg">')))
        .to eq('/b.jpg')
      expect(described_class.from_card(card('<img width="1" height="1" data-srcset="/c.jpg 2x">'))).to eq('/c.jpg')
      expect(described_class.from_card(card('<img src="/real.jpg" width="1" height="1">'))).to be_nil
      expect(described_class.from_card(card('<img src="/real.jpg" width="1" height="1" data-x="1">'))).to be_nil
    end

    it 'reads a noscript twin source for a 1x1 placeholder and its replaced lazy attribute no more',
       :aggregate_failures do
      html = '<img src="/spacer.gif" width="1" height="1" data-src="/ph.jpg"><noscript><img src="/r.jpg"></noscript>'
      expect(described_class.from_card(card(html))).to eq('/r.jpg')
    end

    it 'finds a lazy image and a density srcset', :aggregate_failures do
      expect(described_class.from_card(card('<img src="/spacer.gif" data-src="/real.jpg">'))).to eq('/real.jpg')
      expect(described_class.from_card(card('<img srcset="/a.jpg 1x, /b.jpg 2x">'))).to eq('/b.jpg')
    end

    it 'skips an img that is a beacon by its declared size', :aggregate_failures do
      html = '<img src="/t.png" width="1" height="1"><img src="/real.jpg">'
      expect(described_class.from_card(card(html))).to eq('/real.jpg')
      expect(described_class.from_card(card('<img srcset="/t.png 2x" width="1" height="1">'))).to be_nil
    end
  end
end
