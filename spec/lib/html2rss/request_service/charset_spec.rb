# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::RequestService::Charset do
  describe '.decode' do
    context 'with a windows-1258 page' do
      let(:bytes) { File.binread('spec/fixtures/windows_1258_vietnamese.html') }
      let(:expected) { "<!doctype html><title>x</title><h1>Ti\u00EA\u0301ng Vi\u00EA\u0323t \u0110\u0103 \u20AC</h1>" }

      it 'decodes Vietnamese text through the WHATWG index (combining marks, no NFC)' do
        expect(described_class.decode(bytes, 'windows-1258')).to eq(expected)
      end

      it 'decodes it from a meta declaration too' do
        html = '<meta charset="windows-1258">'
        expect(described_class.decode("#{html}\xEA\xEC".b)).to eq("#{html}\u00EA\u0301")
      end
    end

    {
      'UTF-8' => ["\xEF\xBB\xBFCaff\xC3\xA8".b, 'Caffè'],
      'UTF-16BE' => ["\xFE\xFF\x00C\x00\xE8".b, 'Cè'],
      'UTF-16LE' => ["\xFF\xFEC\x00\xE8\x00".b, 'Cè']
    }.each do |name, (bytes, text)|
      it "strips a #{name} byte order mark and lets it override the Content-Type label" do
        expect(described_class.decode(bytes, 'windows-1252')).to eq(text)
      end
    end

    it 'lets a byte order mark override a meta declaration' do
      expect(described_class.decode("\xEF\xBB\xBF<meta charset=koi8-r>\xC3\xA8".b)).to eq('<meta charset=koi8-r>è')
    end

    it 'prefers a known Content-Type label over the meta declaration' do
      expect(described_class.decode("<meta charset=koi8-r>\xE8".b, ' Latin1 ')).to eq('<meta charset=koi8-r>è')
    end

    it 'falls through an unknown Content-Type label to the meta declaration' do
      expect(described_class.decode("<meta charset=latin1>\xE8".b, 'x-nonsense')).to eq('<meta charset=latin1>è')
    end

    it 'decodes as UTF-8 with replacement when nothing declares an encoding' do
      expect(described_class.decode("Caff\xC3\xA8 \xFF".b)).to eq('Caffè �')
    end

    it 'reads a body tagged with any encoding as bytes' do
      expect(described_class.decode("\xE8".dup.force_encoding(Encoding::UTF_8), 'latin1')).to eq('è')
    end

    it 'decodes every windows-1252 byte, the five undefined ones as C1 controls' do
      bytes = (0x80..0xFF).to_a.pack('C*')

      expect(described_class.decode(bytes, 'windows-1252')).to eq(bytes.force_encoding(Encoding::Windows_1252)
        .encode(Encoding::UTF_8, fallback: ->(char) { char.ord.chr(Encoding::UTF_8) }))
    end

    it 'decodes a byte undefined in a windows table and its WHATWG index as one U+FFFD, keeping the page' do
      expect(described_class.decode("a\xAA\xE1".b, 'windows-1253')).to eq("a\xEF\xBF\xBD\xCE\xB1".dup.force_encoding(Encoding::UTF_8))
    end

    it 'keeps multibyte fallback chains strict: no C1 mapping outside windows tables' do
      expect(described_class.decode("\xD6\xD0\x80".b, 'gb2312')).to eq("\xE4\xB8\xAD\xE2\x82\xAC".dup.force_encoding(Encoding::UTF_8))
    end

    it 'decodes a big5-hkscs label with Big5-HKSCS alone' do
      expect(described_class.decode("\xC6\xA1".b, 'big5-hkscs')).to eq('①')
    end

    it 'normalizes the Content-Type label before choosing its Ruby encodings' do
      expect(described_class.decode("\xC6\xA1".b, ' Big5-HKSCS ')).to eq('①')
    end

    it 'decodes an empty body under a replacement label to an empty string' do
      expect(described_class.decode(''.b, 'replacement')).to eq('')
    end

    it 'decodes a non-empty body under a replacement label to a single U+FFFD' do
      expect(described_class.decode('abc'.b, 'hz-gb-2312')).to eq("\uFFFD")
    end

    it 'decodes x-user-defined from the Content-Type label' do
      expect(described_class.decode("A\x7F\x80\xFF".b, 'x-user-defined')).to eq("A\x7F#{[0xF780, 0xF7FF].pack('U*')}")
    end

    it 'decodes every byte under every WHATWG label to valid UTF-8', :aggregate_failures do
      bytes = (0..0xFF).to_a.pack('C*')

      described_class::Labels::ALL.each_key do |label|
        expect(described_class.decode(bytes, label)).to be_valid_encoding
      end
    end
  end

  describe Html2rss::RequestService::Charset::Windows1258 do
    it 'maps all 256 bytes, ASCII below 0x80 and the WHATWG index above' do
      expect(described_class::TABLE.size).to eq(256)
    end

    it 'holds the 128-entry WHATWG index' do
      expect(described_class::INDEX.size).to eq(128)
    end

    it 'matches every entry of the WHATWG index-windows-1258.txt' do
      expected = File.readlines('spec/fixtures/windows_1258_index.txt', chomp: true, encoding: 'UTF-8').map do |line|
        line.split("\t")[1].hex
      end
      expect(described_class::INDEX).to eq(expected)
    end
  end
end
