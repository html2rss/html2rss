# frozen_string_literal: true

# Strings per microsyntax of the WHATWG HTML Standard section 2.3.5 "Dates and times".
RSpec.describe Html2rss::Html::DatetimeValue do
  describe '.kind' do
    {
      month: %w[2019-07 12345-12],
      date: %w[2019-07-01 2020-02-29 0001-01-01],
      yearless_date: %w[07-01 --07-01 02-29],
      time: %w[12:00 00:00 23:59 12:00:00 12:00:59.5 12:00:59.123],
      local_datetime: ['2019-07-01T12:00', '2019-07-01 12:00', '2019-07-01T12:00:30.5'],
      global_datetime: ['2019-07-01T12:00Z', '2019-07-01 12:00Z', '2019-07-01T12:00:00.123+05:30',
                        '2019-07-01T12:00-0800', '2019-07-01T12:00:00+00:00'],
      week: %w[2019-W27 2020-W53 2019-W01],
      year: %w[2019 12345],
      duration: ['PT1H', 'PT1H30M5.5S', 'P1D', 'P2DT12H', '1h 30m', '2w 3d', '30s', '1.5s', '1H 5M']
    }.each do |kind, strings|
      strings.each do |string|
        it "reads #{string.inspect} as a valid #{kind} string" do
          expect(described_class.kind(string)).to eq(kind)
        end
      end
    end

    [
      '2019-7-1', 'July 1 2019', '2019-02-30', '2019-02-29', '2019-13', '2019-00',
      '2019-13-01', '2019-00-10', '2019-07-32', '0000-01-01',
      '24:00', '12:60', '12:00:60', '12:00.5', '1:00', '12:00:00.1234x', '2019-07-01T24:00', '2019-07-01T12:00+24:00',
      '2019-07-01T12:00+05', '2019-07-01T12:00+05:60', '2019-07-01t12:00', '2019-07-01T12:00z',
      '2019-07-01T12:00 +0200', '2019-07-01T', '2019-W00', '2019-W53', '2019-W54', '2019-w27', '--02-30', '2019/07/01',
      '', ' ', ' 2019-07-01', '2019-07-01 ', "2019-07-01\n", '2019-07-01T12:00Z ', 'garbage', 'soon', '2 hours ago',
      '123', '2019-07-01T12:00:00Zjunk', 'P', 'PT', 'P1DT', 'P1Y', 'P1M', '1.5m', '1h 1h', '1d2x', '1,5s'
    ].each do |string|
      it "rejects #{string.inspect}" do
        expect(described_class.kind(string)).to be_nil
      end
    end

    it 'reads nil as no value' do
      expect(described_class.kind(nil)).to be_nil
    end

    it 'counts a leap day only in leap years' do
      expect(%w[2000-02-29 1900-02-29 2100-02-29 2024-02-29].map { described_class.kind(_1) })
        .to eq([:date, nil, nil, :date])
    end
  end

  describe '.reading' do
    let(:time) { Nokogiri::HTML5('<time></time>').at_css('time') }

    it 'returns the attribute when it is a valid date, local date-time, global date-time or week',
       :aggregate_failures do
      %w[2019-07-01 2019-07-01T12:00 2019-07-01T12:00:00.123+05:30 2019-W27].each do |value|
        expect(described_class.reading(time, value) { 'July 2, 2019' }).to eq(value)
      end
    end

    it 'returns the text when the attribute is invalid', :aggregate_failures do
      ['garbage', '2019-7-1', 'July 1 2019', '1561982400', ' 2019-07-01 ', '', nil].each do |value|
        expect(described_class.reading(time, value) { 'July 1, 2019' }).to eq('July 1, 2019')
      end
    end

    it 'returns the text when the attribute names no day', :aggregate_failures do
      %w[2019-07 07-01 12:00 2019 PT1H].each do |value|
        expect(described_class.reading(time, value) { 'July 1, 2019' }).to eq('July 1, 2019')
      end
    end

    it 'reads ins and del like time', :aggregate_failures do
      doc = Nokogiri::HTML5('<ins></ins><del></del>')
      %w[ins del].each do |name|
        expect(described_class.reading(doc.at_css(name), 'garbage') { 'text' }).to eq('text')
        expect(described_class.reading(doc.at_css(name), '2019-07-01') { 'text' }).to eq('2019-07-01')
      end
    end

    it 'reads an SST node by its symbol name', :aggregate_failures do
      html = '<article><time datetime="2019-07-01">x</time><div datetime="garbage">y</div></article>'
      nodes = document_for(html).root.each_node.select { _1.attrs.datetime }
      expect(nodes.map { |node| described_class.reading(node, node.attrs.datetime) { 'text' } })
        .to eq(%w[2019-07-01 garbage])
    end

    it 'returns the attribute as written on any other element, without asking for text', :aggregate_failures do
      doc = Nokogiri::HTML5('<div></div><span></span>')
      values = %w[2019-07-01 garbage 12:00]
      %w[div span].product(values).each do |name, value|
        expect(described_class.reading(doc.at_css(name), value) { raise 'text asked' }).to eq(value)
      end
    end
  end
end
