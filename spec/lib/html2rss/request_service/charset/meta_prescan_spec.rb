# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::RequestService::Charset::MetaPrescan do
  describe '.call' do
    {
      '<meta charset=WINDOWS-1252>' => 'windows-1252',
      '<meta charset="latin1">' => 'latin1',
      "<meta charset=' KOI8-R '>" => 'koi8-r',
      '<META CHARSET=l2>' => 'l2',
      '<meta/charset=l3>' => 'l3',
      "<meta\ncharset = \"l4\" >" => 'l4',
      '<meta http-equiv="Content-Type" content="text/html; charset=EUC-KR">' => 'euc-kr',
      '<meta content="text/html; charset=\'sjis\'" http-equiv=content-type>' => 'sjis',
      '<meta http-equiv=content-type content="text/html;charset=gbk;x">' => 'gbk',
      '<meta charset="bogus"><meta charset="big5">' => 'big5',
      '<meta content="charset=koi8-u" charset="l5">' => 'l5',
      '<meta charset="l6" charset="koi8-r">' => 'l6',
      '<meta http-equiv=content-type content="charset=bogus"><meta charset=l9>' => 'l9',
      '<meta charset="utf-16le">' => 'utf-8',
      '<meta charset="utf-16be">' => 'utf-8',
      '<meta charset="x-user-defined">' => 'windows-1252',
      '<!--><meta charset=koi8-r>' => 'koi8-r',
      '<!---><meta charset=ibm866> -->' => 'ibm866',
      '<div title="<meta charset=koi8-r>"><meta charset=l1>' => 'l1',
      "<div title='>'><meta charset=l1>" => 'l1',
      '<p data-x=a>text<meta charset=l1>' => 'l1',
      '</p x="<meta charset=koi8-r>"><meta charset=l1>' => 'l1',
      '<?xml charset=koi8-r?><meta charset=l1>' => 'l1',
      '<!doctype html><meta charset=l1>' => 'l1',
      '<1 <meta charset=l1>' => 'l1',
      '<meta ==l1 charset=l2>' => 'l2',
      '<meta x="a"charset=l1>' => 'l1',
      "<meta x='a'charset=l1>" => 'l1',
      '<meta x="a"/charset=l1>' => 'l1',
      "<meta charset\n=\nl1 />" => 'l1',
      '<meta charset=l1>' => 'l1',
      '<meta HTTP-EQUIV=CONTENT-TYPE CONTENT="text/html; CHARSET=L1">' => 'l1',
      '<meta http-equiv=content-type content="text/html"><meta charset=l2>' => 'l2',
      '<meta x charset=l1>' => 'l1',
      '<meta x="a"  charset=l1>' => 'l1',
      '<meta x="" charset=l1>' => 'l1',
      "<meta x='' charset=l1>" => 'l1',
      '<meta charset=l1 x=>' => 'l1',
      '<meta charset=l1 x=y>' => 'l1',
      '<meta charset=l1 http-equiv=content-type content="charset=koi8-r">' => 'l1',
      '<P x="<meta charset=koi8-r>"><meta charset=l1>' => 'l1'
    }.each do |html, label|
      it("reads #{html.inspect} as #{label}") { expect(described_class.call(html.b)).to eq(label) }
    end

    [
      'charset=windows-1252 in visible text',
      '<!-- <meta charset=koi8-r> -->',
      '<!-- <meta charset=koi8-r>',
      '<!-- --!><meta charset=koi8-r>',
      '--> <!-- <meta charset=koi8-r> -->',
      '<meta content="text/html; charset=koi8-r">',
      '<meta http-equiv="refresh" content="charset=koi8-r">',
      '<meta http-equiv=content-type content="charset=">',
      '<meta http-equiv=content-type content="charset=\'koi8-r">',
      '<meta charset="bogus">',
      '<meta charset="koi8-r"',
      '<meta charset="koi8-r>',
      '<meta charset>',
      '<meta>',
      '<metacharset=koi8-r>',
      '<meta content="charset=koi8-r" charset="bogus" http-equiv=content-type>',
      '<p <meta charset=koi8-r>',
      '<! <meta charset=koi8-r>',
      '<meta charset charset=koi8-r>',
      '<meta charset=bogus http-equiv=content-type content="text/html; charset=koi8-r">',
      '<meta http-equiv=content-type content>',
      '<!-- a > b <meta charset=koi8-r> -->',
      '<meta http-equiv content="charset=koi8-r">',
      ''
    ].each do |html|
      it("finds no label in #{html.inspect}") { expect(described_class.call(html.b)).to be_nil }
    end

    it 'reads only the first 1024 bytes', :aggregate_failures do
      expect(described_class.call("#{'x' * 997}<meta charset=l1>".b)).to eq('l1')
      expect(described_class.call("#{'x' * 1008}<meta charset=l1>".b)).to be_nil
    end
  end
end
