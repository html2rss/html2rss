# frozen_string_literal: true

RSpec.describe Html2rss::Selectors::Extractors do
  let(:doc) { Nokogiri::HTML5('<html><body><p>a</p><p>b</p><a href="/a">x</a><b>b</b></body></html>') }

  describe '.element' do
    it 'returns the node itself when no selector is given' do
      expect(described_class.element(doc, nil)).to be(doc)
    end

    it 'returns every match for a selector' do
      expect(described_class.element(doc, 'p').size).to eq(2)
    end
  end

  describe '.first_element' do
    it 'returns the document without a selector' do
      expect(described_class.first_element(doc, nil)).to be(doc)
    end

    it 'returns only the first match', :aggregate_failures do
      first = described_class.first_element(doc, 'p')

      expect(first).to be_a(Nokogiri::XML::Element)
      expect(first.text).to eq('a')
    end
  end
end
