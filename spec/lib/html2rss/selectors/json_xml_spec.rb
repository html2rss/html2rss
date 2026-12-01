# frozen_string_literal: true

RSpec.describe Html2rss::Selectors::JsonXml do
  describe '.call' do
    before do
      allow(Html2rss::Log).to receive(:debug)
    end

    context 'with object being an object' do
      let(:object) { { 'data' => [{ 'title' => 'Headline', 'url' => 'https://example.com' }] } }
      let(:xml) do
        '<object><data><array><object><title>Headline</title><url>https://example.com</url></object></array></data></object>'
      end

      it 'converts the hash to xml and logs the conversion', :aggregate_failures do
        expect(described_class.call(object)).to eq xml
        expect(Html2rss::Log).to have_received(:debug)
          .with(match(/#{Regexp.escape(described_class.to_s)}: converted object to XML \(\d+ bytes\)/))
      end
    end

    context 'with object being an array' do
      let(:object) { [{ 'title' => 'Headline', 'url' => 'https://example.com' }] }
      let(:xml) do
        '<array><object><title>Headline</title><url>https://example.com</url></object></array>'
      end

      it 'converts the hash to xml' do
        expect(described_class.call(object)).to eq xml
      end
    end

    context 'with key names that need normalising' do
      it 'downcases keys' do
        expect(described_class.call({ 'workSummary' => 'W' })).to eq '<object><worksummary>W</worksummary></object>'
      end

      it 'keeps valid XML name characters', :aggregate_failures do
        expect(described_class.call({ 'a-b' => 1 })).to eq '<object><a-b>1</a-b></object>'
        expect(described_class.call({ 'a.b' => 1 })).to eq '<object><a.b>1</a.b></object>'
        expect(described_class.call({ '_a1' => 1 })).to eq '<object><_a1>1</_a1></object>'
        expect(described_class.call({ sym: 1 })).to eq '<object><sym>1</sym></object>'
      end

      it 'wraps the value of a key that is not a valid XML name in a generic object', :aggregate_failures do
        expect(described_class.call({ '@id' => { 'title' => 'T' } }))
          .to eq '<object><object><object><title>T</title></object></object></object>'
        expect(described_class.call({ '0' => 'z' })).to eq '<object><object>z</object></object>'
      end

      it 'wraps keys with a space, colon or trailing symbol', :aggregate_failures do
        ['a b', 'a:b', 'a@', 7].each do |key|
          expect(described_class.call({ key => 'z' })).to eq '<object><object>z</object></object>'
        end
      end

      it 'wraps non-ASCII keys and leading - or . keys', :aggregate_failures do
        %w[é 日本 ª -a .a].each do |key|
          expect(described_class.call({ key => 'z' })).to eq '<object><object>z</object></object>'
        end
      end

      it 'downcases upper-case ASCII keys' do
        expect(described_class.call({ 'ABC' => 'z' })).to eq '<object><abc>z</abc></object>'
      end

      it 'escapes values' do
        expect(described_class.call({ 'a' => '<b>&' })).to eq '<object><a>&lt;b&gt;&amp;</a></object>'
      end
    end
  end
end
