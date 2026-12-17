# frozen_string_literal: true

require 'nokogiri'

RSpec.describe Html2rss::FeedBuilder::Rss do
  describe 'XML 1.0 characters' do
    let(:channel) { RssRoundtrip.channel }
    let(:dirty_article) do
      article(title: "Bad\u0001 title\u0008", description: "Bad\u0001 text\u001F",
              author: "Ann\u0002", categories: ["News\u0003"])
    end

    def strict_parse(articles, channel: self.channel)
      xml = described_class.new(channel:, articles:, generator: 'spec').call.to_s
      Nokogiri::XML(xml, &:strict)
    end

    def article(**attrs)
      Html2rss::Article.new(url: 'https://example.com/a', title: 'Headline', **attrs)
    end

    it 'keeps XML-illegal control characters out of title, description, author and categories',
       :aggregate_failures do
      item = strict_parse([dirty_article]).at_xpath('//item')

      expect(item.at_xpath('title').text).to eq('Bad title')
      expect(item.at_xpath('description').text).to include('Bad text')
      expect(item.at_xpath('*[local-name()="creator"]').text).to eq('Ann')
      expect(item.at_xpath('category').text).to eq('News')
    end

    it 'keeps XML-illegal control characters out of the channel title and description', :aggregate_failures do
      dirty = RssRoundtrip.channel.with(title: "C\u0005", description: "D\u0006")
      doc = strict_parse([article], channel: dirty)

      expect(doc.at_xpath('//channel/title').text).to eq('C')
      expect(doc.at_xpath('//channel/description').text).to eq('D')
    end

    context 'with a podcast item, a podcast channel, a generator and a stylesheet' do
      let(:doc) do
        podcast = article(guid: "g\u0004", enclosures: [{ url: Html2rss::Url.from_absolute('https://example.com/a.mp3'),
                                                          type: "audio/mpeg\u0007" }])
        dirty = RssRoundtrip.channel.with(author: "Pod\u0002cast", categories: [["Tech\u0003", "News\u0004"]])
        xml = described_class.new(channel: dirty, articles: [podcast], generator: "gen\u0001",
                                  stylesheets: [{ href: "/s\u0005.css", type: 'text/css' }]).call.to_s
        Nokogiri::XML(xml, &:strict)
      end

      it 'strips guid, enclosure type and generator', :aggregate_failures do
        expect(doc.at_xpath('//item/guid').text).not_to match(/[\u0000-\u0008]/)
        expect(doc.at_xpath('//item/enclosure')['type']).to eq('audio/mpeg')
        expect(doc.at_xpath('//channel/generator').text).to eq('gen')
      end

      it 'strips itunes author and category', :aggregate_failures do
        expect(doc.at_xpath('//*[local-name()="author"]').text).to eq('Podcast')
        expect(doc.at_xpath('//*[local-name()="category"]')['text']).to eq('Tech')
      end
    end

    it 'keeps emoji and joiners in a title' do
      title = "\u{1F469}‍\u{1F4BB} ‌z"

      expect(strict_parse([article(title:)]).at_xpath('//item/title').text).to eq(title)
    end

    describe 'Unicode tag characters' do
      def tags(text) = text.chars.map { (0xE0000 + _1.ord).chr('UTF-8') }.join

      def flag(code) = "\u{1F3F4}#{tags(code)}\u{E007F}"

      it 'strips them from title, description and categories', :aggregate_failures do
        item = strict_parse([article(title: "Tram#{tags('ignore')} depot", description: "Body#{tags('x')} text",
                                     categories: ["News#{tags('y')}"])]).at_xpath('//item')

        expect(item.at_xpath('title').text).to eq('Tram depot')
        expect(item.at_xpath('description').text).to include('Body text')
        expect(item.at_xpath('category').text).to eq('News')
      end

      it 'keeps the England, Scotland and Wales flags', :aggregate_failures do
        flags = %w[gbeng gbsct gbwls].map { flag(_1) }

        expect(flags.map { described_class.xml_text("a#{_1}b") }).to eq(flags.map { "a#{_1}b" })
        expect(described_class.xml_text('Zürich 日本 🏴 😀')).to eq('Zürich 日本 🏴 😀')
      end

      it 'strips a non-RGI subdivision flag and tags smuggled after a flag', :aggregate_failures do
        expect(described_class.xml_text("a#{flag('ussct')}b")).to eq("a\u{1F3F4}b")
        expect(described_class.xml_text("a#{flag('gbeng')}#{tags('ignore')}b")).to eq("a#{flag('gbeng')}b")
        expect(described_class.xml_text("a\u{1F3F4}#{tags('ignore')}\u{E007F}b")).to eq("a\u{1F3F4}b")
      end
    end

    describe '.xml_text' do
      let(:subclass) { Class.new(String) }

      it 'keeps valid text and non-strings as they are', :aggregate_failures do
        url = Html2rss::Url.from_absolute('https://example.com/')
        valid = "a\tb\nc\r\u{10000}\uFFFD\u007F"

        expect(described_class.xml_text(valid)).to eq(valid)
        expect(described_class.xml_text(url)).to equal(url)
        expect(described_class.xml_text(nil)).to be_nil
      end

      it 'drops every character outside the XML 1.0 Char production, also from a String subclass',
         :aggregate_failures do
        expect(described_class.xml_text("a\u0000b\u000B\u000C\u001Fc\uFFFEd\uFFFF")).to eq('abcd')
        expect(described_class.xml_text(subclass.new("a\u0001b"))).to eq('ab')
      end
    end
  end
end
