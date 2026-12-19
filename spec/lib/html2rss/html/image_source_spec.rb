# frozen_string_literal: true

require 'support/linear_work'

RSpec.describe Html2rss::Html::ImageSource do
  it 'keeps every regexp constant linear-time' do
    expect { LinearWork.assert_linear_regexps(described_class) }.not_to raise_error
  end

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
      [->(n) { "/a.jpg#{' ' * n}1x" }, ->(n) { ('/a.jpg 1x, ' * n)[0, n] }, ->(n) { "/#{'.' * n}jpg" }].each do |gen|
        growth = LinearWork.growth(300, 3_000) do |n|
          value = gen.call(n)
          -> { lazy({ 'data-foo' => value }) }
        end

        expect(growth).to be < 2
      end
    end

    describe 'Readability test pages (trimmed, Apache-2.0)' do
      def images(name)
        file = File.join(__dir__, '../../../fixtures/auto_source/readability_lazy_images', "#{name}.html")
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
end
