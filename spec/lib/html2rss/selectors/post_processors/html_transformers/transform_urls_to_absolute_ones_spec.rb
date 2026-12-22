# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Selectors::PostProcessors::HtmlTransformers::TransformUrlsToAbsoluteOnes do
  subject(:transformer) { described_class.new('https://example.com/section/') }

  describe '#call' do
    subject(:call) { transformer.call(node_name: node.name, node:) }

    let(:document) do
      Nokogiri::HTML5(<<~HTML)
        <html><body>
          <a href="/post">link</a>
          <img src="pic.png">
          <iframe src="/embed"></iframe>
          <p>text</p>
        </body></html>
      HTML
    end
    let(:node) { document.at(selector) }

    context 'when the node is a link' do
      let(:selector) { 'a' }

      it 'rewrites its href to an absolute url' do
        expect { call }.to change { node['href'] }.from('/post').to('https://example.com/post')
      end
    end

    context 'when the node is an image' do
      let(:selector) { 'img' }

      it 'rewrites its src against the base url' do
        expect { call }.to change { node['src'] }.from('pic.png').to('https://example.com/section/pic.png')
      end
    end

    context 'when the node is a lazy image' do
      let(:document) do
        Nokogiri::HTML5('<img src="data:image/gif;base64,R0lG" data-src="real.jpg"><img src="a.jpg" data-src="b.jpg">' \
                        '<img src="spacer.gif">')
      end

      it 'makes its lazy source the src, absolute', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        transformer.call(node_name: 'img', node: document.css('img')[0])
        transformer.call(node_name: 'img', node: document.css('img')[1])
        transformer.call(node_name: 'img', node: document.css('img')[2])

        expect(document.css('img').map { _1['src'] }).to eq(
          %w[https://example.com/section/real.jpg https://example.com/section/b.jpg https://example.com/section/spacer.gif]
        )
      end
    end

    context 'when the node is an iframe' do
      let(:selector) { 'iframe' }

      it 'rewrites its src to an absolute url' do
        expect { call }.to change { node['src'] }.from('/embed').to('https://example.com/embed')
      end
    end

    context 'when the node is not a url-bearing element' do
      let(:selector) { 'p' }

      it 'leaves the document untouched and returns nil', :aggregate_failures do
        before_html = document.to_html

        expect(call).to be_nil
        expect(document.to_html).to eq(before_html)
      end
    end

    context 'when the image has a srcset' do
      def srcset_after_call(input)
        node = Nokogiri::HTML5(%(<img srcset="#{input}">)).at('img')
        transformer.call(node_name: 'img', node:)
        node['srcset']
      end

      it 'resolves relative and protocol-relative candidates, keeping descriptors' do
        expect(srcset_after_call('/a.jpg 1x, b.jpg 2x, //cdn.test/c.jpg 480w')).to eq(
          'https://example.com/a.jpg 1x, https://example.com/section/b.jpg 2x, https://cdn.test/c.jpg 480w'
        )
      end

      it 'keeps absolute candidates and resolves descriptor-less ones' do
        expect(srcset_after_call('https://x.test/a.jpg 1x, /b.jpg')).to eq(
          'https://x.test/a.jpg 1x, https://example.com/b.jpg'
        )
      end

      it 'drops javascript:, data: and ftp: candidates and keeps the valid ones with descriptors in order' do
        input = 'javascript:alert(1) 1x, /a.jpg 2x, data:image/png;base64,AAA 3x, ftp://x.test/f.jpg 4x, /b.jpg 480w'
        expect(srcset_after_call(input)).to eq('https://example.com/a.jpg 2x, https://example.com/b.jpg 480w')
      end

      it 'removes the srcset when no candidate is http(s) or relative' do
        node = Nokogiri::HTML5('<img srcset="javascript:alert(1) 1x, data:image/png;base64,AAA 2x">').at('img')
        transformer.call(node_name: 'img', node:)
        expect(node.key?('srcset')).to be(false)
      end

      it 'keeps a comma inside a URL' do
        expect(srcset_after_call('/a,b.jpg 1x, /c.jpg 2x')).to eq(
          'https://example.com/a,b.jpg 1x, https://example.com/c.jpg 2x'
        )
      end

      it 'drops only a malformed candidate' do
        expect(srcset_after_call('/a.jpg 1q, /b.jpg 2x')).to eq('https://example.com/b.jpg 2x')
      end

      it 'drops trailing commas of descriptor-less candidates' do
        expect(srcset_after_call('/a.jpg,, /b.jpg 1x')).to eq('https://example.com/a.jpg, https://example.com/b.jpg 1x')
      end

      it 'drops a candidate with a second descriptor, with the stray token' do
        expect(srcset_after_call('/a.jpg 1x 2x, /b.jpg 2x')).to eq('https://example.com/b.jpg 2x')
      end

      it 'removes the srcset when every candidate is dropped' do
        node = Nokogiri::HTML5('<img srcset="/a.jpg 1q">').at('img')
        transformer.call(node_name: 'img', node:)
        expect(node.key?('srcset')).to be(false)
      end

      it 'leaves the srcset of a link untouched' do
        node = Nokogiri::HTML5('<a srcset="/a.jpg 1x">x</a>').at('a')
        expect { transformer.call(node_name: 'a', node:) }.not_to(change { node['srcset'] })
      end

      it 'drops a candidate whose URL cannot resolve' do
        expect(srcset_after_call('http://exa mple/a.jpg 1x, /b.jpg 2x')).to eq('https://example.com/b.jpg 2x')
      end

      it 'leaves an unresolvable src as it is' do
        node = Nokogiri::HTML5('<img src="http://exa mple/a.jpg">').at('img')
        expect { transformer.call(node_name: 'img', node:) }.not_to(change { node['src'] })
      end

      it 'keeps an image without srcset free of one' do
        node = Nokogiri::HTML5('<img src="/a.jpg">').at('img')
        transformer.call(node_name: 'img', node:)
        expect(node.key?('srcset')).to be(false)
      end

      it 'does not touch the srcset of other elements' do
        node = Nokogiri::HTML5('<p srcset="/a.jpg 1x">x</p>').at('p')
        transformer.call(node_name: 'p', node:)
        expect(node['srcset']).to eq('/a.jpg 1x')
      end
    end
  end
end
