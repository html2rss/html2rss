# frozen_string_literal: true

RSpec.describe Html2rss::Article::PublishedAt do
  describe '.parse' do
    it 'reads a naive value as UTC and an offset value as given', :aggregate_failures do
      expect(described_class.parse('2024-05-10 08:30').iso8601).to eq('2024-05-10T08:30:00+00:00')
      expect(described_class.parse('2024-05-10T08:30:00+02:00').iso8601).to eq('2024-05-10T08:30:00+02:00')
    end

    it 'reads an epoch and a DateTime', :aggregate_failures do
      expect(described_class.parse('1700000000').iso8601).to eq('2023-11-14T22:13:20+00:00')
      expect(described_class.parse(" 1700000000\n").iso8601).to eq('2023-11-14T22:13:20+00:00')
      expect(described_class.parse("\n1700000000").iso8601).to eq('2023-11-14T22:13:20+00:00')
      expect(described_class.parse(DateTime.new(2024, 5, 10, 8))).to eq(DateTime.new(2024, 5, 10, 8))
    end

    it 'returns nil for blank, over-long, gated and pre-1995 text', :aggregate_failures do
      expect(described_class.parse(nil)).to be_nil
      expect(described_class.parse("2024-05-10#{' ' * described_class::MAX_CHARS}")).to be_nil
      expect(described_class.parse('$ 2024-05-10')).to be_nil
      expect(described_class.parse('1994-12-31T23:59:59Z')).to be_nil
    end

    it 'keeps a stated date past the guessed-date bound' do
      allow(described_class).to receive(:utc_today).and_return(Date.new(2026, 11, 20))

      expect(described_class.parse('2026-12-20').to_date).to eq(Date.new(2026, 12, 20))
    end

    it 'keeps a value of exactly MAX_CHARS characters' do
      expect(described_class.parse('2024-05-10'.ljust(described_class::MAX_CHARS)).to_date).to eq(Date.new(2024, 5, 10))
    end
  end

  describe '.read' do
    {
      '13/05/24' => '2024-05-13', '01.02.24' => '2024-02-01', '05/13/24' => '2024-05-13',
      '31.12.95' => '1995-12-31', '01/02/89' => '2089-02-01', 'am 13.05.24 um 10:30' => '2024-05-13T10:30',
      '2024-05-13' => '2024-05-13', '13.05.2024' => '2024-05-13', '05/13/2024' => '2024-05-13',
      '13.08.24' => '2024-08-13', '09/13/24' => '2024-09-13', '05/12/24' => '2024-12-05', '13.05.08' => '2008-05-13',
      '01.02.90' => '1990-02-01'
    }.each do |text, iso|
      it "reads #{text} day first as #{iso}" do
        expect(described_class.read(text)).to eq(DateTime.parse(iso))
      end
    end

    it 'returns nil without a segment' do
      expect(described_class.read(nil)).to be_nil
    end

    it 'leaves a mixed-separator or longer number to the general reading', :aggregate_failures do
      expect(described_class.read('13/05.24')).not_to eq(DateTime.new(2024, 5, 13))
      expect(described_class.read('1.13.05.24')).not_to eq(DateTime.new(2024, 5, 13))
      expect(described_class.read('13.05.24.1')).not_to eq(DateTime.new(2024, 5, 13))
    end

    it 'applies the bounds to a day-first reading', :aggregate_failures do
      expect(described_class.parse('13/05/24').to_date).to eq(Date.new(2024, 5, 13))
      expect(described_class.parse('13/05/89')).not_to be_nil # 2089: a stated date has no upper bound
      expect(Html2rss::AutoSource::ArticleRules::Date.parse_datetime('13/05/89', time_zone: nil)).to be_nil
      expect(described_class.parse('13/13/24')).to be_nil
    end
  end

  describe '.plausible?' do
    before { allow(described_class).to receive(:utc_today).and_return(Date.new(2026, 11, 20)) }

    it 'bounds a guessed date by 1995 and the end of tomorrow (UTC)', :aggregate_failures do
      expect(described_class.plausible?(described_class::EARLIEST, guessed: true)).to be(true)
      expect(described_class.plausible?(DateTime.new(1994, 12, 31, 23, 59, 59), guessed: true)).to be(false)
      expect(described_class.plausible?(DateTime.new(2026, 11, 21, 23, 59, 59), guessed: true)).to be(true)
      expect(described_class.plausible?(DateTime.new(2026, 11, 22), guessed: true)).to be(false)
      expect(described_class.plausible?(DateTime.new(2026, 12, 20), guessed: true)).to be(false)
    end

    it 'bounds a stated date by 1995 only', :aggregate_failures do
      expect(described_class.plausible?(DateTime.new(1994, 12, 31, 23, 59, 59), guessed: false)).to be(false)
      expect(described_class.plausible?(DateTime.new(2027, 6, 1), guessed: false)).to be(true)
    end
  end

  describe '.utc_today' do
    it 'is the current calendar day in UTC' do
      allow(Time).to receive(:now).and_return(Time.new(2026, 11, 20, 23, 30, 0, '-05:00'))

      expect(described_class.utc_today).to eq(Date.new(2026, 11, 21))
    end
  end
end
