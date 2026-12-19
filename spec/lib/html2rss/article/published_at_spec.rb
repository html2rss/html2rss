# frozen_string_literal: true

RSpec.describe Html2rss::Article::PublishedAt do
  describe '.parse' do
    it 'reads a naive value as UTC and an offset value as given', :aggregate_failures do
      expect(described_class.parse('2024-05-10 08:30', guessed: false).iso8601).to eq('2024-05-10T08:30:00+00:00')
      expect(described_class.parse('2024-05-10T08:30:00+02:00',
                                   guessed: false).iso8601).to eq('2024-05-10T08:30:00+02:00')
    end

    it 'reads an epoch and a DateTime', :aggregate_failures do
      expect(described_class.parse('1700000000', guessed: false).iso8601).to eq('2023-11-14T22:13:20+00:00')
      expect(described_class.parse(" 1700000000\n", guessed: false).iso8601).to eq('2023-11-14T22:13:20+00:00')
      expect(described_class.parse("\n1700000000", guessed: false).iso8601).to eq('2023-11-14T22:13:20+00:00')
      expect(described_class.parse(DateTime.new(2024, 5, 10, 8), guessed: false)).to eq(DateTime.new(2024, 5, 10, 8))
    end

    it 'returns nil for blank, over-long, gated and pre-1995 text', :aggregate_failures do
      expect(described_class.parse(nil, guessed: false)).to be_nil
      expect(described_class.parse("2024-05-10#{' ' * described_class::MAX_CHARS}", guessed: false)).to be_nil
      expect(described_class.parse('$ 2024-05-10', guessed: false)).to be_nil
      expect(described_class.parse('1994-12-31T23:59:59Z', guessed: false)).to be_nil
    end

    it 'keeps a stated date past the guessed-date bound' do
      allow(described_class).to receive(:utc_today).and_return(Date.new(2026, 11, 20))

      expect(described_class.parse('2026-12-20', guessed: false).to_date).to eq(Date.new(2026, 12, 20))
    end

    it 'keeps a value of exactly MAX_CHARS characters' do
      expect(described_class.parse('2024-05-10'.ljust(described_class::MAX_CHARS),
                                   guessed: false).to_date).to eq(Date.new(2024, 5, 10))
    end
  end

  describe '.components' do
    it 'stays linear on a long run of letters' do
      expect { Timeout.timeout(1) { described_class::WORD_MONTH.match?("#{'a' * 100_000} 2026") } }.not_to raise_error
    end

    it 'rejects a word between day and year that is no month', :aggregate_failures do
      expect(described_class.components('30. Foobar 2026')).to be_nil
      expect(described_class.components('Foobar 30, 2026')).to be_nil
      expect(described_class.components('30. October 2026')).to include(mon: 10, mday: 30, year: 2026)
    end

    it 'keeps numeric dates and times with words', :aggregate_failures do
      expect(described_class.components('30.10.2026 14:30 Uhr')).to include(mon: 10)
      expect(described_class.components('10:00')).to eq(hour: 10, min: 0)
    end
  end

  describe '.parse with an unknown month word' do
    it 'is no date, rather than today at 00:00:30', :aggregate_failures do
      expect(described_class.parse('30. Foobar 2026', guessed: false)).to be_nil
      expect(described_class.parse('Foobar 30, 2026', guessed: true)).to be_nil
    end

    it 'reads a translated month in the channel zone' do
      expect(described_class.parse('30. Oktober 2026 14:30', guessed: false, time_zone: 'Europe/Berlin').iso8601)
        .to eq('2026-10-30T14:30:00+01:00')
    end
  end

  describe '.segment' do
    it 'translates month words before the gate' do
      expect(described_class.segment('15. Oktober 2026')).to eq('15. October 2026')
    end

    it 'passes a strict ISO timestamp whole, past the phone-number rule' do
      expect(described_class.segment('2024-05-10T08:30:00.000+02:00')).to eq('2024-05-10T08:30:00.000+02:00')
    end

    it 'cuts text to MAX_SEGMENT_CHARS before counting digits', :aggregate_failures do
      expect(described_class.segment("#{'x' * 42}2024-05-10")).to eq("#{'x' * 42}2024-05-10")
      expect(described_class.segment("#{'x' * 49}2024-05-10 more")).to be_nil
    end

    it 'needs 4-18 digits, or 1-18 beside an English month name', :aggregate_failures do
      expect(described_class.segment('Dec 8')).to eq('Dec 8')
      expect(described_class.segment('No. 7 of 9')).to be_nil
      expect(described_class.segment('May')).to be_nil
      expect(described_class.segment('2024-05-10 1234567890123')).to be_nil
    end

    it 'rejects a discarded shape' do
      expect(described_class.segment('$ 2024-05-10')).to be_nil
    end
  end

  describe '.epoch' do
    it 'reads padded seconds and milliseconds in base 10', :aggregate_failures do
      expect(described_class.epoch('0999999999').iso8601).to eq('2001-09-09T01:46:39+00:00')
      expect(described_class.epoch('1700000000500').iso8601(3)).to eq('2023-11-14T22:13:20.500+00:00')
      expect(described_class.epoch('17000000000')).to be_nil
    end
  end

  describe '.read' do
    it 'is no date for an unknown month word or no segment', :aggregate_failures do
      expect(described_class.read('30. Foobar 2026')).to be_nil
      expect(described_class.read(nil)).to be_nil
    end

    it 'swaps a month above 12 with the day, keeping the time and offset', :aggregate_failures do
      expect(described_class.read('05/13/2024 10:30:15 +1400')).to eq(DateTime.new(2024, 5, 13, 10, 30, 15, '+14:00'))
      expect(described_class.read('05/13/2024 10:30:15 -0530')).to eq(DateTime.new(2024, 5, 13, 10, 30, 15, '-05:30'))
      expect(described_class.read('13/13/2024')).to be_nil
    end

    {
      '13/05/24' => '2024-05-13', '01.02.24' => '2024-02-01', '05/13/24' => '2024-05-13',
      '31.12.95' => '1995-12-31', '01/02/89' => '2089-02-01', "13.05.24\t 10:30" => '2024-05-13T10:30',
      '13/05/24 10:30:15' => '2024-05-13T10:30:15',
      '2024-05-13' => '2024-05-13', '13.05.2024' => '2024-05-13', '05/13/2024' => '2024-05-13',
      '13.08.24' => '2024-08-13', '09/13/24' => '2024-09-13', '05/12/24' => '2024-12-05', '13.05.08' => '2008-05-13',
      '01.02.90' => '1990-02-01'
    }.each do |text, iso|
      it "reads #{text} day first as #{iso}" do
        expect(described_class.read(text)).to eq(DateTime.parse(iso))
      end
    end

    it 'keeps the general reading for a value that is not wholly a day-first date', :aggregate_failures do
      ['Python 3.12.10', 'v2.10.15', 'am 13.05.24 um 10:30', '13.05.24 x'].each do |text|
        expect(described_class.read(text)).to eq(DateTime.parse(text)), text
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
      expect(described_class.parse('13/05/24', guessed: false).to_date).to eq(Date.new(2024, 5, 13))
      expect(described_class.parse('13/05/89', guessed: false)).not_to be_nil # 2089: a stated date has no upper bound
      expect(Html2rss::AutoSource::ArticleRules::Date.parse_datetime('13/05/89', time_zone: nil)).to be_nil
      expect(described_class.parse('13/13/24', guessed: false)).to be_nil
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

  describe '.parse with a time zone' do
    it 'reads a naive value in the zone and keeps a stated offset', :aggregate_failures do
      expect(described_class.parse('2024-07-12T09:00:00', guessed: false, time_zone: 'Europe/Berlin').iso8601)
        .to eq('2024-07-12T09:00:00+02:00')
      expect(described_class.parse('2024-07-12T09:00:00Z', guessed: false, time_zone: 'Europe/Berlin').offset).to eq(0)
      expect(described_class.parse('2024-07-12 10:00 EST', guessed: false, time_zone: 'Europe/Berlin').iso8601)
        .to eq('2024-07-12T10:00:00-05:00')
    end

    it 'reads a blank zone as UTC' do
      expect(described_class.parse('2024-07-12T09:00:00', guessed: false, time_zone: '').iso8601)
        .to eq('2024-07-12T09:00:00+00:00')
    end

    it 'treats an unknown word or a stray letter as no zone, but z as UTC', :aggregate_failures do
      ['12.07.2024 10:00 Uhr', '2024-07-12 10:00 h'].each do |text|
        expect(described_class.parse(text, guessed: false, time_zone: 'Europe/Berlin').iso8601)
          .to eq('2024-07-12T10:00:00+02:00'), text
      end
      expect(described_class.parse('2024-07-12 10:00 z', guessed: false, time_zone: 'Europe/Berlin').offset).to eq(0)
    end

    it 'applies the guessed bound when guessed' do
      allow(described_class).to receive(:utc_today).and_return(Date.new(2026, 11, 20))

      expect(described_class.parse('2026-12-20', guessed: true, time_zone: 'Asia/Tokyo')).to be_nil
    end
  end

  describe '.localize' do
    it 'reads a doubled DST fall-back time as standard time' do
      expect(described_class.localize(DateTime.new(2024, 10, 27, 2, 30), 'Europe/Berlin').iso8601)
        .to eq('2024-10-27T02:30:00+01:00')
    end

    it 'reads a time skipped by DST as UTC' do
      expect(described_class.localize(DateTime.new(2024, 3, 31, 2, 30), 'Europe/Berlin').iso8601)
        .to eq('2024-03-31T02:30:00+00:00')
    end

    it 'reads a nil zone as UTC' do
      expect(described_class.localize(DateTime.new(2024, 3, 31, 2, 30), nil).iso8601).to eq('2024-03-31T02:30:00+00:00')
    end
  end

  describe '.utc_today' do
    it 'is the current calendar day in UTC' do
      allow(Time).to receive(:now).and_return(Time.new(2026, 11, 20, 23, 30, 0, '-05:00'))

      expect(described_class.utc_today).to eq(Date.new(2026, 11, 21))
    end
  end
end
