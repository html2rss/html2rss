# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Html::NoscriptImage do
  describe '.of', :aggregate_failures do
    def twin(html) = described_class.of(Nokogiri::HTML5.fragment(html).at('img'))

    it 'finds the one image in the noscript right after the placeholder' do
      expect(twin('<img src="p.gif"><noscript><img src="/r.jpg"></noscript>')['src']).to eq('/r.jpg')
    end

    it 'finds it through single-image wrappers' do
      expect(twin('<span><img src="p.gif"></span><noscript><div><img src="/r.jpg"></div></noscript>')['src'])
        .to eq('/r.jpg')
    end

    it 'looks past a wrapper only when the placeholder is its sole, text-free content' do # rubocop:disable RSpec/ExampleLength
      noscript = '<noscript><img src="/r.jpg"></noscript>'
      expect(twin("<div><img src=\"p.gif\"><span>x</span></div>#{noscript}")).to be_nil
      expect(twin("<div>text<img src=\"p.gif\"></div>#{noscript}")).to be_nil
      expect(twin("<div><span>x</span><img src=\"p.gif\"></div>#{noscript}")).to be_nil
      expect(twin("<div><span></span><img src=\"p.gif\"></div>#{noscript}")).to be_nil
      expect(twin("<div><img src=\"p.gif\"></div>#{noscript}")['src']).to eq('/r.jpg')
    end

    it 'finds nothing for a noscript that is not directly after, or holds more than one image or text' do # rubocop:disable RSpec/ExampleLength
      expect(twin('<img src="p.gif"><p>x</p><noscript><img src="/r.jpg"></noscript>')).to be_nil
      expect(twin('<img src="p.gif"><noscript><img src="/r.jpg"><img src="/s.jpg"></noscript>')).to be_nil
      expect(twin('<img src="p.gif"><noscript><img src="/r.jpg"> text</noscript>')).to be_nil
      expect(twin('<img src="p.gif"><noscript><p>no image</p></noscript>')).to be_nil
      expect(twin('<img src="p.gif">')).to be_nil
      expect(described_class.of(nil)).to be_nil
      expect(twin('<img src="p.gif"><div><img src="/r.jpg"></div>')).to be_nil
      paragraph = Nokogiri::HTML5.fragment('<p>x</p><noscript><img src="/r.jpg"></noscript>').at('p')
      expect(described_class.of(paragraph)).to be_nil
    end
  end

  describe '.carried', :aggregate_failures do
    def carried(html)
      img = Nokogiri::HTML5.fragment(html).at('img')
      described_class.carried(img, described_class.of(img))
    end

    it 'takes what the twin has, falls back to its own src and srcset, never to its size' do
      expect(carried('<img src="/o.jpg" srcset="/o2.jpg 2x" width="1" height="2"><noscript>' \
                     '<img src="/r.jpg" width="9"></noscript>'))
        .to eq('src' => '/r.jpg', 'srcset' => '/o2.jpg 2x', 'width' => '9')
    end

    it 'leaves out an attribute neither has' do
      expect(carried('<img><noscript><img srcset="/r.jpg 2x"></noscript>')).to eq('srcset' => '/r.jpg 2x')
    end

    it 'is nil without a twin or for a twin with neither src nor srcset' do
      expect(carried('<img src="/o.jpg">')).to be_nil
      expect(carried('<img src="/o.jpg"><noscript><img width="5" data-x="1"></noscript>')).to be_nil
      expect(described_class.carried(Nokogiri::HTML5.fragment('<img>').at('img'), nil)).to be_nil
    end
  end

  describe '.carried with blank twin values', :aggregate_failures do
    def carried(html)
      img = Nokogiri::HTML5.fragment(html).at('img')
      described_class.carried(img, described_class.of(img))
    end

    it 'treats a blank or whitespace-only src and srcset as absent' do
      expect(carried('<img src="/o.jpg"><noscript><img src=""></noscript>')).to be_nil
      expect(carried('<img src="/o.jpg"><noscript><img src="  " srcset="   "></noscript>')).to be_nil
      expect(carried('<img src="/o.jpg"><noscript><img src="" srcset="/r.jpg 2x"></noscript>'))
        .to eq('src' => '/o.jpg', 'srcset' => '/r.jpg 2x')
    end
  end

  describe '.replaced', :aggregate_failures do
    def replaced(html) = described_class.replaced(described_class.of(Nokogiri::HTML5.fragment(html).at('img')))

    it 'names the lazy attributes the twin supplies a replacement for' do
      expect(replaced('<img><noscript><img src="/r.jpg"></noscript>')).to eq(%w[data-src data-lazy-src data-original])
      expect(replaced('<img><noscript><img srcset="/r.jpg 2x"></noscript>')).to eq(%w[data-srcset])
      expect(replaced('<img><noscript><img src="/r.jpg" srcset="/r.jpg 2x"></noscript>'))
        .to eq(%w[data-src data-lazy-src data-original data-srcset])
    end

    it 'names none without a twin or for blank values' do
      expect(replaced('<img>')).to eq([])
      expect(replaced('<img><noscript><img src=" " srcset=""></noscript>')).to eq([])
    end
  end

  describe '.sole_wrapped?', :aggregate_failures do
    def wrapped?(html, doc: false)
      root = doc ? Nokogiri::HTML5(html) : Nokogiri::HTML5.fragment(html)
      described_class.sole_wrapped?(root.at('img'))
    end

    it 'is true for the only element of a parent with no text beyond whitespace' do
      expect(wrapped?("<div>\n  <img src=\"p.gif\">\n  </div>")).to be(true)
    end

    it 'is false beside a sibling element, even an empty one, before or after' do
      expect(wrapped?('<div><span></span><img src="p.gif"></div>')).to be(false)
      expect(wrapped?('<div><img src="p.gif"><span></span></div>')).to be(false)
    end

    it 'is false with text in the parent, directly under the body, or without an element parent' do
      expect(wrapped?('<div>x<img src="p.gif"></div>')).to be(false)
      expect(wrapped?('<img src="p.gif">')).to be(false)
      expect(wrapped?('<body><img src="p.gif"></body>', doc: true)).to be(false)
    end
  end

  describe '.single_image', :aggregate_failures do
    def single(html) = described_class.single_image(Nokogiri::HTML5.fragment(html).at('noscript'))

    it 'goes through text-free single-child elements, whitespace included' do
      expect(single("<noscript>\n <div>\n <img src=\"/r.jpg\">\n </div>\n </noscript>")['src']).to eq('/r.jpg')
    end

    it 'finds nothing past text, a second element or a non-image leaf' do
      expect(single('<noscript><div>x<img src="/r.jpg"></div></noscript>')).to be_nil
      expect(single('<noscript><img src="/r.jpg"><img src="/s.jpg"></noscript>')).to be_nil
      expect(single('<noscript><p></p></noscript>')).to be_nil
    end
  end

  describe 'Readability lazy-image-1 test page (trimmed, Apache-2.0)' do
    def images(name)
      file = File.join(__dir__, '../../../fixtures/auto_source/readability_lazy_images', "#{name}.html")
      Nokogiri::HTML5(File.read(file)).css('img')
    end

    it 'lazy-image-1: the noscript twin follows a placeholder, also through a sole wrapper' do
      twins = images('lazy-image-1').select { _1['src'].nil? || _1['src'].include?('?q=20') }
                                    .map { described_class.of(_1)['src'] }
      expect(twins).to eq(%w[https://miro.medium.com/max/3788/1*5o3M5niyi911waUrKWVZ0Q.png
                             https://miro.medium.com/max/1994/1*8uOdeOfnUzTaFIY1r7oAMg.png])
    end
  end
end
