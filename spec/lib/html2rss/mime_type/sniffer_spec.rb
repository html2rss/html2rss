# frozen_string_literal: true

RSpec.describe Html2rss::MimeType::Sniffer do
  describe '.sniff?' do
    it 'sniffs a missing, unparsable or unknown type', :aggregate_failures do
      [nil, 'unknown/unknown', 'application/unknown', '*/*'].each do |value|
        expect(described_class).to be_sniff(Html2rss::MimeType.parse(value))
      end
    end

    it 'trusts a specific type, including text/plain and application/octet-stream', :aggregate_failures do
      %w[text/html application/xml application/json text/css text/plain application/octet-stream].each do |value|
        expect(described_class).not_to be_sniff(Html2rss::MimeType.parse(value))
      end
    end
  end

  describe '.html?' do
    it 'matches each pattern case-insensitively after leading whitespace', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      patterns = ['<!DOCTYPE HTML', '<HTML', '<HEAD', '<SCRIPT', '<IFRAME', '<H1', '<DIV', '<FONT', '<TABLE', '<A',
                  '<STYLE', '<TITLE', '<B', '<BODY', '<BR', '<P', '<!--']
      patterns.each do |pattern|
        expect(described_class).to be_html("\t\n\f\r #{pattern.downcase}>")
        expect(described_class).to be_html("#{pattern} ")
      end
    end

    it 'needs a tag-terminating byte', :aggregate_failures do
      expect(described_class).not_to be_html('<html')
      expect(described_class).not_to be_html('<htmlx>')
      expect(described_class).not_to be_html('<bodyx>')
    end

    it 'is not fooled by other markup or vertical whitespace', :aggregate_failures do
      expect(described_class).not_to be_html('<rss version="2.0">')
      expect(described_class).not_to be_html("\v<html>")
      expect(described_class).not_to be_html('{"a": 1}')
      expect(described_class).not_to be_html(nil)
    end

    it 'reads only the 1445-byte resource header', :aggregate_failures do
      expect(described_class).not_to be_html("#{' ' * 1445}<html>")
      expect(described_class).to be_html("#{' ' * 1439}<html>")
    end
  end

  describe '.feed?' do
    it 'finds an RSS or Atom root', :aggregate_failures do
      expect(described_class).to be_feed('<rss version="2.0"></rss>')
      expect(described_class).to be_feed('<feed xmlns="http://www.w3.org/2005/Atom"></feed>')
    end

    it 'skips a byte order mark, whitespace, comments, processing instructions and declarations' do
      body = "\xEF\xBB\xBF \n<?xml version=\"1.0\"?><!-- c --><!DOCTYPE rss><?pi?><rss>"
      expect(described_class).to be_feed(body)
    end

    it 'ends each kind of markup at its own terminator', :aggregate_failures do
      expect(described_class).to be_feed('<!-- a > b --><rss>')
      expect(described_class).to be_feed('<?xml a > b ?><rss>')
      expect(described_class).to be_feed('<!DOCTYPE a b><rss>')
      expect(described_class).not_to be_feed('<!-- a > b ?> <rss>')
    end

    it 'needs both RSS 1.0 namespaces on an rdf:RDF root', :aggregate_failures do
      rdf = 'xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"'
      rss = 'xmlns="http://purl.org/rss/1.0/"'
      expect(described_class).to be_feed("<rdf:RDF #{rdf} #{rss}>")
      expect(described_class).not_to be_feed("<rdf:RDF #{rdf}>")
      expect(described_class).not_to be_feed("<rdf:RDF #{rss}>")
    end

    it 'rejects other roots and unterminated markup', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      expect(described_class).not_to be_feed('<html><rss></rss></html>')
      expect(described_class).not_to be_feed('<svg xmlns="http://www.w3.org/2000/svg"></svg>')
      expect(described_class).not_to be_feed('<!-- <rss>')
      expect(described_class).not_to be_feed('<?xml <rss>')
      expect(described_class).not_to be_feed('<!DOCTYPE <rss>')
      expect(described_class).not_to be_feed('text <rss>')
      expect(described_class).not_to be_feed(nil)
    end
  end
end
