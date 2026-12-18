# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Selectors::PostProcessors::HtmlTransformers::UnwrapNoscriptImage do
  subject(:transformer) { described_class.new }

  let(:fragment) do
    Nokogiri::HTML5.fragment('<p><img src="p.gif" data-src="/ph.jpg" width="1" height="1" alt="a">' \
                             '<noscript><img src="/r.jpg" srcset="/r2.jpg 2x" width="60"></noscript></p>')
  end

  it 'gives the placeholder the noscript image source, srcset and size, keeping its other attributes' do
    transformer.call(node_name: 'img', node: fragment.at('img'))
    expect(fragment.at('img').attributes.transform_values(&:value))
      .to eq('alt' => 'a', 'src' => '/r.jpg', 'srcset' => '/r2.jpg 2x', 'width' => '60')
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
end
