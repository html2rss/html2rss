# frozen_string_literal: true

RSpec.describe Html2rss::AutoSource::ArticleRules::Image do
  describe '.each_srcset_candidate' do
    def candidates(string)
      [].tap { |out| described_class.each_srcset_candidate(string) { |url, descriptor| out << [url, descriptor] } }
    end

    it 'pairs each URL with its descriptor, keeping commas inside URLs', :aggregate_failures do
      expect(candidates('/a,b.jpg 1x, /c.jpg 480w')).to eq([['/a,b.jpg', '1x'], ['/c.jpg', '480w']])
      expect(candidates("  /a.jpg\t2x,/b.jpg\n3x ")).to eq([['/a.jpg', '2x'], ['/b.jpg', '3x']])
    end

    it 'yields descriptor-less candidates without their trailing commas', :aggregate_failures do
      expect(candidates('/a.jpg,, /b.jpg 1x')).to eq([['/a.jpg', ''], ['/b.jpg', '1x']])
      expect(candidates('/a.jpg')).to eq([['/a.jpg', '']])
      expect(candidates(',, ,')).to eq([])
    end

    it 'drops a candidate followed by a second descriptor, with the stray token', :aggregate_failures do
      expect(candidates('/a.jpg 1x 2x, /b.jpg 2x')).to eq([['/b.jpg', '2x']])
      expect(candidates('/a.jpg 1x 1.5x /b.jpg 2x')).to eq([['/b.jpg', '2x']])
      expect(candidates('/a.jpg 1x 2x, /b.jpg,, /c.jpg 1x')).to eq([['/b.jpg', ''], ['/c.jpg', '1x']])
      expect(candidates('/a.jpg 100w 100w, /b.jpg 1x 1w, /c.jpg 1h 2w 3h, /d.jpg 1x')).to eq([['/d.jpg', '1x']])
      expect(candidates('/a.jpg 1w b.jpg 2w')).to eq([['/a.jpg', '1w'], ['b.jpg', '2w']])
    end

    it 'keeps a width followed by a height, which is not an error' do
      expect(candidates('/a.jpg 100w 50h, /b.jpg 10w')).to eq([['/a.jpg', '100w'], ['/b.jpg', '10w']])
    end

    it 'does not yield multibyte URLs split' do
      expect(candidates('/\u00fc.jpg 1x')).to eq([['/\u00fc.jpg', '1x']])
    end
  end

  describe '.srcset_descriptor?' do
    it 'accepts widths and pixel densities only', :aggregate_failures do
      %w[480w 1x 1.5x .5x 100h].each { |token| expect(described_class.srcset_descriptor?(token)).to be(true) }
      ['', 'w', 'x', '.x', '..x', '1.2.3x', '1q', '1', 'ax', '1 x', 'b.jpg'].each do |token|
        expect(described_class.srcset_descriptor?(token)).to be(false)
      end
    end
  end

  describe '.remote_src?' do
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
      expect(described_class.largest_from_srcsets(['/files/report.pdf 800w'])).to be_nil
      expect(described_class.best_from_styles(["background:url('/files/report.pdf')"])).to be_nil
    end
  end

  describe '.largest_from_srcsets' do
    it 'picks the largest width candidate and skips data URLs' do
      srcsets = [
        'data:image/jpeg;base64,abc 100w, https://example.com/a.jpg 200w, https://example.com/b.jpg 800w'
      ]
      expect(described_class.largest_from_srcsets(srcsets)).to eq('https://example.com/b.jpg')
    end

    it 'takes the later candidate of equal size, across attributes too' do
      srcsets = ['https://example.com/a.webp 200w, https://example.com/b.jpg 200w', 'https://example.com/c.png 200w']

      expect(described_class.largest_from_srcsets(srcsets)).to eq('https://example.com/c.png')
    end

    it 'skips oversized srcset attributes' do
      oversized = "#{'a' * (described_class::MAX_ATTR_CHARS + 1)} 800w"
      expect(described_class.largest_from_srcsets([oversized])).to be_nil
    end

    it 'keeps commas inside URL tokens' do
      srcsets = ['image,with,commas.jpg 256w, another,image,with,commas.jpg 1w']
      expect(described_class.largest_from_srcsets(srcsets)).to eq('image,with,commas.jpg')
    end

    it 'handles candidates joined by comma without spaces' do
      srcsets = ['https://example.com/a.jpg 88w,https://example.com/b.jpg 175w']
      expect(described_class.largest_from_srcsets(srcsets)).to eq('https://example.com/b.jpg')
    end

    it 'tolerates input that ends inside each token kind', :aggregate_failures do
      expect(described_class.largest_from_srcsets(['', ' , ', 'a.jpg', 'a.jpg ', 'a.jpg 100'])).to be_nil
      expect(described_class.largest_from_srcsets(['a.jpg 100w'])).to eq('a.jpg')
      expect(described_class.largest_from_srcsets(['a.jpg 100h'])).to eq('a.jpg')
    end

    it 'sizes a width that is followed by a height' do
      expect(described_class.largest_from_srcsets(['/a.jpg 100w 50h, /b.jpg 10w'])).to eq('/a.jpg')
    end

    it 'sizes only whole-number widths and heights', :aggregate_failures do
      expect(described_class.largest_from_srcsets(['a.jpg 1.5w', 'b.jpg 2x'])).to be_nil
      expect(described_class.largest_from_srcsets(['a.jpg 1.5w, b.jpg 10w'])).to eq('b.jpg')
    end

    it 'skips invalid candidates and continues with the next one', :aggregate_failures do
      expect(described_class.largest_from_srcsets(['junk 12x, ok.jpg 5w'])).to eq('ok.jpg')
      expect(described_class.largest_from_srcsets(['nodescriptor, ok.jpg 5w'])).to eq('ok.jpg')
      expect(described_class.largest_from_srcsets(["a.jpg\t1w,\nb.jpg\r\f2w"])).to eq('b.jpg')
    end

    it 'rejects descriptors without digits or with another unit', :aggregate_failures do
      expect(described_class.largest_from_srcsets(['a.jpg w, b.jpg 2x'])).to be_nil
      expect(described_class.largest_from_srcsets(['a.jpg 0w'])).to eq('a.jpg')
    end

    it 'reads descriptors as decimal and resumes right after the unit', :aggregate_failures do
      expect(described_class.largest_from_srcsets(['a.jpg 010w, b.jpg 9w'])).to eq('a.jpg')
      expect(described_class.largest_from_srcsets(['a.jpg 1w b.jpg 2w'])).to eq('b.jpg')
    end

    it 'keeps multibyte URLs intact with byte-based offsets' do
      srcsets = ['https://example.com/bild-ü.jpg 200w, https://example.com/日本語/ä😀.jpg 800w']
      expect(described_class.largest_from_srcsets(srcsets)).to eq('https://example.com/日本語/ä😀.jpg')
    end

    it 'parses descriptors that follow multibyte URLs' do
      srcsets = ['/é.jpg 900w, /a.jpg 100w']
      expect(described_class.largest_from_srcsets(srcsets)).to eq('/é.jpg')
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
end
