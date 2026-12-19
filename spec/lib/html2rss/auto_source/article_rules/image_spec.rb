# frozen_string_literal: true

RSpec.describe Html2rss::AutoSource::ArticleRules::Image do
  it 'keeps a pdf out of a style url' do
    expect(described_class.best_from_styles(["background:url('/files/report.pdf')"])).to be_nil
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
      oversized = "background: url('#{'x' * (Html2rss::Html::ImageSource::MAX_ATTR_CHARS + 1)}');"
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
