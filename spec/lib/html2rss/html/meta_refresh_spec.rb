# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Html::MetaRefresh do
  describe '.parse' do
    {
      '0;url=x' => [0, 'x'],
      '5, URL=\'x\'' => [5, 'x'],
      '  3 ; url = "x" ' => [3, 'x'],
      '5;URL=/a' => [5, '/a'],
      "0;url='/a'" => [0, '/a'],
      '0, /a' => [0, '/a'],
      '0 /a' => [0, '/a'],
      '0;url = /a b' => [0, '/a b'],
      '0;url=/a ' => [0, '/a'],
      '0;"/a" tail' => [0, '/a'],
      '0;url="/a" tail' => [0, '/a'],
      '0;url=\'/a' => [0, '/a'],
      '1.5;url=x' => [1, 'x'],
      '.5;url=x' => [0, 'x'],
      '1.2.3;url=x' => [1, 'x'],
      '0;ur=x' => [0, 'ur=x'],
      '0;url' => [0, 'url'],
      '0;urlx=y' => [0, 'urlx=y'],
      '0;u' => [0, 'u'],
      '0;url=;x' => [0, ';x'],
      '0' => [0, nil],
      '7' => [7, nil],
      '0;' => [0, nil],
      '0;url=' => [0, nil],
      '0;url=""' => [0, nil],
      '0 ;' => [0, nil],
      '' => nil,
      ' ' => nil,
      'abc' => nil,
      ';url=/a' => nil,
      '-1;url=/a' => nil,
      '5x' => nil,
      '5;' => [5, nil],
      '1.5x' => nil
    }.each do |content, expected|
      it "reads #{content.inspect} as #{expected.inspect}" do
        refresh = described_class.parse(content)

        expect(refresh && [refresh.delay, refresh.url]).to eq(expected)
      end
    end

    it 'reads nil as no refresh' do
      expect(described_class.parse(nil)).to be_nil
    end
  end

  describe '.target_in' do
    def doc(html) = Nokogiri::HTML5(html)

    it 'takes the first refresh naming a target and matches http-equiv case-insensitively', :aggregate_failures do
      html = '<meta http-equiv="content-type" content="0;url=/no"><meta http-equiv="refresh" content="3">' \
             '<meta http-equiv=" REFRESH " content="0;url=/yes"><meta http-equiv="refresh" content="0;url=/later">'

      expect(described_class.target_in(doc(html))).to eq('/yes')
      expect(described_class.target_in(doc('<meta name="refresh" content="0;url=/no">'))).to be_nil
    end
  end
end
