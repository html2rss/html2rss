# frozen_string_literal: true

RSpec.describe Html2rss::Selectors::Extractors::Attribute do
  subject { described_class.new(xml, **options).call }

  let(:xml) { Nokogiri.HTML('<div><time datetime="2019-07-01">...</time></div>') }
  let(:options) { { selector: 'time', attribute: 'datetime' } }

  it { is_expected.to eq '2019-07-01' }

  it 'returns an empty string when no element matches' do
    expect(described_class.new(xml, selector: 'span', attribute: 'datetime').call).to eq ''
  end

  it 'returns an empty string when the attribute is missing' do
    expect(described_class.new(xml, selector: 'time', attribute: 'title').call).to eq ''
  end

  it 'accepts omitted attribute name' do
    expect { described_class.new(xml, selector: 'time') }.not_to raise_error
  end

  it 'accepts omitted selector' do
    expect { described_class.new(xml, attribute: 'datetime') }.not_to raise_error
  end

  describe 'the datetime attribute' do
    def extract(html, attribute: 'datetime')
      described_class.new(Nokogiri.HTML(html), selector: 'time', attribute:).call
    end

    it 'returns a valid date-time as written' do
      expect(extract('<time datetime="2019-07-01T12:00:00.123+05:30">July 1</time>'))
        .to eq '2019-07-01T12:00:00.123+05:30'
    end

    it 'returns the visible text for an invalid value', :aggregate_failures do
      ['garbage', '2019-7-1', '2019-02-30', '24:00', '1561982400', ' 2019-07-01 ', ''].each do |value|
        expect(extract(%(<time datetime="#{value}">  July 1,\n 2019 </time>))).to eq 'July 1, 2019'
      end
    end

    it 'returns the visible text for a valid value that names no day', :aggregate_failures do
      %w[12:00 2019-07 07-01].each do |value|
        expect(extract(%(<time datetime="#{value}">July 1, 2019</time>))).to eq 'July 1, 2019'
      end
    end

    it 'leaves any other attribute as written' do
      expect(extract('<time title="garbage" datetime="2019-07-01">July 1</time>', attribute: 'title')).to eq 'garbage'
    end
  end

  describe 'schema export' do
    it 'exports the attribute extractor schema', :aggregate_failures do
      expect(Html2rss::Selectors::SchemaExport.for_extractor(name: :attribute, klass: described_class)).to eq(
        type: 'string', const: 'attribute', title: 'attribute',
        description: described_class::DESCRIPTION, examples: ['attribute']
      )
    end
  end
end
