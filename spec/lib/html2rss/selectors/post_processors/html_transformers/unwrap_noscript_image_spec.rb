# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Selectors::PostProcessors::HtmlTransformers::UnwrapNoscriptImage do
  subject(:transformer) { described_class.new }

  let(:fragment) do
    Nokogiri::HTML5.fragment('<p><img src="p.gif" data-src="/ph.jpg" width="1" height="1" alt="a">' \
                             '<noscript><img src="/r.jpg" srcset="/r2.jpg 2x" width="60"></noscript></p>')
  end

  it 'removes a noscript with its children' do
    transformer.call(node_name: 'noscript', node: fragment.at('noscript'))
    expect(fragment.at('p').to_html).to eq('<p><img src="p.gif" data-src="/ph.jpg" width="1" height="1" alt="a"></p>')
  end

  it 'empties the noscript before unlinking it' do
    noscript = fragment.at('noscript')
    transformer.call(node_name: 'noscript', node: noscript)
    expect(noscript.children).to be_empty
  end

  it 'leaves an image without a noscript twin and other nodes untouched' do
    lone = Nokogiri::HTML5.fragment('<img src="/a.jpg" data-src="/b.jpg"><p>x</p>')
    transformer.call(node_name: 'img', node: lone.at('img'))
    transformer.call(node_name: 'p', node: lone.at('p'))
    expect(lone.to_html).to eq('<img src="/a.jpg" data-src="/b.jpg"><p>x</p>')
  end

  # Mutant picks specs by method name: these groups run the swap examples for each private method.
  # rubocop:disable RSpec/RepeatedExampleGroupBody
  shared_examples 'swapping' do
    it 'gives the placeholder the noscript image source, srcset and width, dropping the placeholder size' do
      transformer.call(node_name: 'img', node: fragment.at('img'))
      expect(fragment.at('img').attributes.transform_values(&:value))
        .to eq('alt' => 'a', 'src' => '/r.jpg', 'srcset' => '/r2.jpg 2x', 'width' => '60')
    end

    def swapped(html)
      fragment = Nokogiri::HTML5.fragment(html)
      transformer.call(node_name: 'img', node: fragment.at('img'))
      fragment.at('img').attributes.transform_values(&:value)
    end

    it 'keeps a real image whose twin has no source or srcset' do
      expect(swapped('<img src="/real.jpg" data-src="/l.jpg" width="9"><noscript><img data-x="1"></noscript>'))
        .to eq('src' => '/real.jpg', 'data-src' => '/l.jpg', 'width' => '9')
    end

    it 'keeps its own src and lazy src when the twin only has a srcset' do
      expect(swapped('<img src="/real.jpg" data-src="/l.jpg" data-srcset="/l2.jpg 2x"><noscript>' \
                     '<img srcset="/r.jpg 2x"></noscript>'))
        .to eq('src' => '/real.jpg', 'data-src' => '/l.jpg', 'srcset' => '/r.jpg 2x')
    end

    it 'keeps its own srcset and lazy srcset when the twin only has a src' do
      expect(swapped('<img srcset="/o.jpg 2x" data-src="/l.jpg" data-srcset="/l2.jpg 2x"><noscript>' \
                     '<img src="/r.jpg"></noscript>'))
        .to eq('srcset' => '/o.jpg 2x', 'data-srcset' => '/l2.jpg 2x', 'src' => '/r.jpg')
    end

    it 'keeps the image when its twin has a blank src' do
      expect(swapped('<img src="/real.jpg"><noscript><img src=""></noscript>')).to eq('src' => '/real.jpg')
    end

    it 'drops a placeholder srcset the twin does not replace' do
      expect(swapped('<img src="/spacer.gif" srcset="/spacer.gif 1x"><noscript><img src="/r.jpg"></noscript>'))
        .to eq('src' => '/r.jpg')
    end

    it 'replaces a fetchable srcset of the image by the srcset of the twin' do
      expect(swapped('<img src="/spacer.gif" srcset="/o.jpg 2x"><noscript><img srcset="/r.jpg 3x"></noscript>'))
        .to eq('src' => '/spacer.gif', 'srcset' => '/r.jpg 3x')
    end

    it 'treats a whitespace-only twin srcset as absent' do
      expect(swapped('<img src="/spacer.gif" srcset="/spacer.gif 1x"><noscript><img src="/r.jpg" srcset="  "></noscript>'))
        .to eq('src' => '/r.jpg')
    end

    it 'keeps the srcset of the twin as is' do
      expect(swapped('<img src="/spacer.gif"><noscript><img srcset="/spacer.gif 1x"></noscript>'))
        .to eq('src' => '/spacer.gif', 'srcset' => '/spacer.gif 1x')
    end

    it 'keeps a fetchable srcset of the image beside a twin with only a src' do
      expect(swapped('<img src="/spacer.gif" srcset="/o.jpg 2x"><noscript><img src="/r.jpg"></noscript>'))
        .to eq('src' => '/r.jpg', 'srcset' => '/o.jpg 2x')
    end
  end

  describe '#swap' do
    it_behaves_like 'swapping'
  end

  describe '#own_srcset_usable?' do
    it_behaves_like 'swapping'
  end
  # rubocop:enable RSpec/RepeatedExampleGroupBody
end
