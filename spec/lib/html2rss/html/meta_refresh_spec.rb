# frozen_string_literal: true

require 'spec_helper'

# rubocop:disable RSpec/ExampleLength
RSpec.describe Html2rss::Html::MetaRefresh do
  describe '.parse' do
    {
      '0;url=x' => 'x',
      '5, URL=\'x\'' => 'x',
      '  3 ; url = "x" ' => 'x',
      '5;URL=/a' => '/a',
      "0;url='/a'" => '/a',
      '0, /a' => '/a',
      '0 /a' => '/a',
      '0;url = /a b' => '/a b',
      '0;url=/a ' => '/a',
      '0;"/a" tail' => '/a',
      '0;url="/a" tail' => '/a',
      '0;url=\'/a' => '/a',
      '1.5;url=x' => 'x',
      '.5;url=x' => 'x',
      '1.2.3;url=x' => 'x',
      '0;ur=x' => 'ur=x',
      '0;url' => 'url',
      '0;urlx=y' => 'urlx=y',
      '0;u' => 'u',
      '0;url=;x' => ';x',
      '0' => :none,
      '7' => :none,
      '0;' => :none,
      '5;' => :none,
      '0;url=' => :none,
      '0;url=""' => :none,
      '0 ;' => :none,
      '' => :invalid,
      ' ' => :invalid,
      'abc' => :invalid,
      ';url=/a' => :invalid,
      '-1;url=/a' => :invalid,
      '5x' => :invalid,
      '1.5x' => :invalid
    }.each do |content, expected|
      it "reads #{content.inspect} as #{expected.inspect}" do
        refresh = described_class.parse(content)

        expect(refresh).to eq(
          case expected
          when :invalid then nil
          when :none then described_class::Refresh.new(url: nil)
          else described_class::Refresh.new(url: expected)
          end
        )
      end
    end

    it 'reads nil as no refresh' do
      expect(described_class.parse(nil)).to be_nil
    end
  end

  describe '.target_in' do
    def doc(html) = Nokogiri::HTML5(html)

    it 'takes the first valid refresh, matching http-equiv ASCII case-insensitively', :aggregate_failures do
      html = '<meta http-equiv="content-type" content="0;url=/no"><meta http-equiv="Refresh" content="abc">' \
             '<meta http-equiv="REFRESH" content="0;url=/yes"><meta http-equiv="refresh" content="0;url=/later">'

      expect(described_class.target_in(doc(html))).to eq('/yes')
      expect(described_class.target_in(doc('<meta name="refresh" content="0;url=/no">'))).to be_nil
    end

    it 'does not look further when the first valid refresh names no target' do
      html = '<meta http-equiv="refresh" content="3"><meta http-equiv="refresh" content="0;url=/later">'

      expect(described_class.target_in(doc(html))).to be_nil
    end

    it 'does not trim the http-equiv value' do
      expect(described_class.target_in(doc('<meta http-equiv=" refresh " content="0;url=/no">'))).to be_nil
    end
  end
end

# rubocop:enable RSpec/ExampleLength
