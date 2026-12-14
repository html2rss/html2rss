# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::RequestService::Charset do
  describe '.decode' do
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

    it 'does not apply the windows-1252 C1 mapping to other encodings' do
      expect(described_class.decode("a\x81".b, 'windows-1253')).to eq('a�')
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

    it 'maps every WHATWG encoding to Ruby encodings, except the two it decodes itself' do
      expect(described_class::RUBY_ENCODINGS.keys + %w[replacement x-user-defined])
        .to match_array(described_class::Labels::BY_ENCODING.keys)
    end
  end
end
