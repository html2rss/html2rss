# frozen_string_literal: true

RSpec.describe Html2rss::FeedBuilder::Rss::Stylesheet do
  let(:rss_maker) { RSS::Maker::RSS20.new }
  let(:stylesheet_config) do
    described_class.new(
      href: 'http://example.com/style.css',
      type: 'text/css',
      media: 'all'
    )
  end

  describe '.add' do
    it 'adds stylesheet XML tags to the RSS maker' do
      expect do
        described_class.add(rss_maker, [stylesheet_config])
      end.to change { rss_maker.xml_stylesheets.size }.by(1)
    end
  end

  describe '.add with a text/xsl entry' do
    let(:xsl) { described_class.new(href: '/rss.xsl', type: 'text/xsl') }

    before do
      described_class.reset_warned!
      allow(Html2rss::Log).to receive(:event)
    end

    it 'logs the deprecation once per process across renders' do
      2.times { described_class.add(RSS::Maker::RSS20.new, [xsl]) }

      expect(Html2rss::Log).to have_received(:event).once
    end

    it 'keeps only the css entry', :aggregate_failures do
      described_class.add(rss_maker, [xsl, stylesheet_config])

      expect(rss_maker.xml_stylesheets.map(&:href)).to eq(['http://example.com/style.css'])
    end

    it 'logs one deprecation warning naming the dropped href' do
      described_class.add(rss_maker, [xsl, stylesheet_config])

      expect(Html2rss::Log).to have_received(:event)
        .once.with(:warn, 'stylesheet.deprecated', hash_including(href: '/rss.xsl'))
    end
  end

  describe '#initialize' do
    context 'with valid parameters' do
      it 'creates a Stylesheet object', :aggregate_failures do
        stylesheet = described_class.new(href: 'http://example.com/style.css', type: 'text/css')

        expect(stylesheet.href).to eq('http://example.com/style.css')
        expect(stylesheet.type).to eq('text/css')
        expect(stylesheet.media).to eq('all')
      end

      it 'accepts string subclasses for href and media', :aggregate_failures do
        href = Class.new(String).new('http://example.com/style.css')
        media = Class.new(String).new('screen')
        sheet = described_class.new(href:, type: 'text/css', media:)
        expect(sheet.href).to equal(href)
        expect(sheet.media).to equal(media)
      end
    end

    context 'with an invalid href' do
      it 'raises InvalidOption' do
        expect do
          described_class.new(href: 123, type: 'text/css')
        end.to raise_error(Html2rss::InvalidOption, 'stylesheet.href must be a String')
      end
    end

    context 'with an invalid type' do
      it 'raises InvalidOption' do
        expect do
          described_class.new(href: 'http://example.com/style.css', type: 'invalid/type')
        end.to raise_error(Html2rss::InvalidOption, 'stylesheet.type invalid')
      end
    end

    context 'with an invalid media' do
      it 'raises InvalidOption' do
        expect do
          described_class.new(href: 'http://example.com/style.css', type: 'text/css', media: 123)
        end.to raise_error(Html2rss::InvalidOption, 'stylesheet.media must be a String')
      end
    end
  end
end
