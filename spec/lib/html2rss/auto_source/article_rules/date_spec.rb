# frozen_string_literal: true

require 'support/linear_work'

RSpec.describe Html2rss::AutoSource::ArticleRules::Date do
  it 'keeps every regexp constant linear-time' do
    # DATE_SHAPES use bounded counted repeats, which Regexp.linear_time? rejects; they only ever see
    # at most Article::PublishedAt::MAX_CHARS characters (see .date_shaped?).
    capped = { DATE_SHAPES: 'bounded repeats on input capped at PublishedAt::MAX_CHARS' }

    expect { LinearWork.assert_linear_regexps(described_class, except: capped) }.not_to raise_error
  end

  it 'reads a date scattered over fragment lines and strips it from the lines', :aggregate_failures do
    lines = ['November', '25', ',', '2026', '| 20:15 PM', 'Body text stays.']

    expect(described_class.earliest([], leftover_lines: lines).to_s).to start_with('2026-11-25T')
    expect(described_class.without_dates(lines)).to eq(['Body text stays.'])
    expect(described_class.without_dates(nil)).to eq([])
  end

  it 'finds a lone date line wherever it stands among other lines', :aggregate_failures do
    expect(described_class.without_dates(['2026-11-27', 'Body text stays.'])).to eq(['Body text stays.'])
    expect(described_class.without_dates(['Intro line.', '2026-11-27', 'Body text stays.']))
      .to eq(['Intro line.', 'Body text stays.'])
    expect(described_class.without_dates(['Intro line.', 'Other line.', '2026-11-27']))
      .to eq(['Intro line.', 'Other line.'])
  end

  describe '.datetimes' do
    def nodes_of(html) = hold_document(document_for(html)).root.each_node.to_a

    it 'keeps a valid datetime and swaps an invalid one of a time for its text' do
      html = '<div><time datetime="2019-07-01">x</time><time datetime="garbage">July 1, 2019</time>' \
             '<time datetime=" 2019-07-01 ">padded</time><time>no attribute</time></div>'

      expect(described_class.datetimes(nodes_of(html))).to eq(['2019-07-01', 'July 1, 2019', 'padded'])
    end

    it 'drops the invalid datetime of an ins or del, whose text is already a leftover line' do
      html = '<div><ins datetime="junk">July 1, 2019</ins><del datetime="2019-07-01">x</del></div>'

      expect(described_class.datetimes(nodes_of(html))).to eq(['2019-07-01'])
    end

    it 'passes the datetime of any other element on as written' do
      html = '<div datetime="junk"><span datetime=" July 1 2019 ">x</span></div>'

      expect(described_class.datetimes(nodes_of(html))).to eq(['junk', ' July 1 2019 '])
    end
  end

  describe 'non-English month names' do
    {
      '30. Oktober 2026' => '2026-10-30', '15 de septiembre de 2026' => '2026-09-15',
      '3 września 2026' => '2026-09-03', 'października 3, 2026' => '2026-10-03'
    }.each do |text, day|
      it "reads #{text}", :aggregate_failures do
        expect(described_class.date_shaped?(text)).to be true
        expect(described_class.earliest([], leftover_lines: [text]).to_date.iso8601).to eq day
      end
    end

    it 'reads an unknown month word as no date' do
      expect(described_class.earliest(['30. Foobar 2026'], leftover_lines: ['30. Foobar 2026'])).to be_nil
    end
  end

  describe '.without_dates properties' do
    it 'keeps an ordered subset of the lines', :property do
      forall(TextGenerators.line_soup) do |lines|
        kept = described_class.without_dates(lines).map(&:object_id)
        expect(lines.map(&:object_id).select { |id| kept.include?(id) }).to eq(kept)
      end
    end

    it 'reads date_shaped? and earliest as total over any text', :aggregate_failures, :property do
      forall(TextGenerators.valid_text, TextGenerators.line_soup) do |text, lines|
        expect { described_class.date_shaped?(text) }.not_to raise_error
        expect { described_class.earliest([text], leftover_lines: lines) }.not_to raise_error
      end
    end

    it 'reads 50_000 character adversarial lines in linear time' do
      growth = TextGenerators.adversarial_growth(prefix: '1 Nov', suffix: '2026') do |t|
        [described_class.date_shaped?(t), described_class.earliest([t], leftover_lines: [t]),
         described_class.without_dates([t, t])]
      end
      expect(growth).to be < 2
    end
  end

  describe '.at_midnight' do
    it 'is local midnight of the day in the time zone' do
      result = described_class.at_midnight(Date.new(2026, 11, 20), time_zone: 'Europe/Berlin')

      expect(result.to_s).to eq('2026-11-20T00:00:00+01:00')
    end
  end

  describe '.parse_datetime' do
    it 'reads a naive value in the time zone and keeps an explicit offset', :aggregate_failures do
      expect(described_class.parse_datetime('2024-07-12T09:00:00', time_zone: 'Europe/Berlin').iso8601)
        .to eq('2024-07-12T09:00:00+02:00')
      expect(described_class.parse_datetime('2024-07-12T09:00:00Z', time_zone: 'Europe/Berlin').offset).to eq(0)
      expect(described_class.parse_datetime('2024-07-12T09:00:00+0500', time_zone: 'Europe/Berlin').hour).to eq(9)
    end

    it 'keeps the instant of a named zone', :aggregate_failures do
      gmt = described_class.parse_datetime('Fri, 12 Jul 2024 10:00:00 GMT', time_zone: 'Europe/Berlin')
      est = described_class.parse_datetime('2024-07-12 10:00 EST', time_zone: 'Europe/Berlin')
      expect(gmt.iso8601).to eq('2024-07-12T10:00:00+00:00')
      expect(est.iso8601).to eq('2024-07-12T10:00:00-05:00')
    end

    it 'reads text with an unknown zone word or a stray letter in the time zone', :aggregate_failures do
      ['12.07.2024 10:00 Uhr', '2024-07-12 10:00 horas', '2024-07-12 10:00 ET',
       '2024-07-12T10:00:00 Europe/Berlin', '2024-07-12 10:00 h'].each do |text|
        expect(described_class.parse_datetime(text, time_zone: 'Europe/Berlin').iso8601)
          .to eq('2024-07-12T10:00:00+02:00')
      end
    end

    it 'keeps a lowercase z as UTC' do
      expect(described_class.parse_datetime('2024-07-12 10:00 z', time_zone: 'Europe/Berlin').offset).to eq(0)
    end

    it 'returns nil for nil and empty input', :aggregate_failures do
      expect(described_class.parse_datetime(nil, time_zone: nil)).to be_nil
      expect(described_class.parse_datetime('', time_zone: nil)).to be_nil
    end

    it 'reads a naive value as UTC without a time zone', :aggregate_failures do
      expect(described_class.parse_datetime('2024-07-12T09:00:00', time_zone: nil).iso8601)
        .to eq('2024-07-12T09:00:00+00:00')
      expect(described_class.parse_datetime('2024-07-12T09:00:00', time_zone: '').iso8601)
        .to eq('2024-07-12T09:00:00+00:00')
    end

    it 'returns nil for blank, over-long, and unparseable text', :aggregate_failures do
      too_long = "2024-07-12#{' ' * Html2rss::Article::PublishedAt::MAX_CHARS}"
      expect(described_class.parse_datetime('', time_zone: nil)).to be_nil
      expect(described_class.parse_datetime(too_long, time_zone: nil)).to be_nil
      expect(described_class.parse_datetime('not a date', time_zone: nil)).to be_nil
    end

    context 'with guessed-date bounds of 1995-01-01 to the end of tomorrow (UTC)' do
      before { allow(Html2rss::Article::PublishedAt).to receive(:utc_today).and_return(Date.new(2026, 11, 20)) }

      {
        '1995-01-01T00:00:00Z' => '1995-01-01T00:00:00+00:00',
        '2026-11-21T23:59:59Z' => '2026-11-21T23:59:59+00:00',
        '2026-11-22T08:00:00+09:00' => '2026-11-22T08:00:00+09:00'
      }.each do |text, iso|
        it "accepts #{text} on the bound" do
          expect(described_class.parse_datetime(text, time_zone: nil).iso8601).to eq(iso)
        end
      end

      %w[1994-12-31T23:59:59Z 1970-01-01T00:00:00Z 2026-11-22T00:00:00Z 2026-11-21T23:00:00-05:00
         2026-12-20 0000000000].each do |text|
        it "rejects #{text} outside the bounds" do
          expect(described_class.parse_datetime(text, time_zone: nil)).to be_nil
        end
      end

      it 'keeps a zone-less date of tomorrow, as a site east of UTC dates its evening items', :aggregate_failures do
        expect(described_class.parse_datetime('2026-11-21 08:00', time_zone: 'Asia/Tokyo').iso8601)
          .to eq('2026-11-21T08:00:00+09:00')
        expect(described_class.parse_datetime('21.11.2026', time_zone: nil).to_date).to eq(Date.new(2026, 11, 21))
      end
    end

    it 'reads 10- and 13-digit epochs as UTC', :aggregate_failures do
      expect(described_class.parse_datetime('1700000000', time_zone: 'Europe/Berlin').iso8601)
        .to eq('2023-11-14T22:13:20+00:00')
      expect(described_class.parse_datetime('1700000000500', time_zone: nil).iso8601(3))
        .to eq('2023-11-14T22:13:20.500+00:00')
      expect(described_class.parse_datetime('17000000000', time_zone: nil)).to be_nil
    end

    it 'reads a padded epoch with a leading zero in base 10', :aggregate_failures do
      expect(described_class.parse_datetime(" 0999999999\n", time_zone: nil).iso8601).to eq('2001-09-09T01:46:39+00:00')
      expect(described_class.parse_datetime('0999999999000', time_zone: nil).iso8601).to eq('2001-09-09T01:46:39+00:00')
    end

    it 'reads two-digit years 90-99 as 19xx and others as 20xx, within the bounds', :aggregate_failures do
      expect(described_class.parse_datetime('10 May 95', time_zone: nil).year).to eq(1995)
      expect(described_class.parse_datetime('10 May 24', time_zone: nil).year).to eq(2024)
      expect(described_class.parse_datetime('10 May 89', time_zone: nil)).to be_nil
    end

    it 'reads an all-numeric two-digit-year date day first in the channel zone', :aggregate_failures do
      expect(described_class.parse_datetime('13/05/24 10:30', time_zone: 'Europe/Berlin').iso8601)
        .to eq('2024-05-13T10:30:00+02:00')
      expect(described_class.earliest([], leftover_lines: ['01.02.24'], time_zone: 'UTC').to_date)
        .to eq(Date.new(2024, 2, 1))
    end

    it 'swaps day and month when the month is above 12', :aggregate_failures do
      expect(described_class.parse_datetime('05/13/2024', time_zone: nil).iso8601).to eq('2024-05-13T00:00:00+00:00')
      expect(described_class.parse_datetime('05/13/2024 10:30', time_zone: 'Europe/Berlin').iso8601)
        .to eq('2024-05-13T10:30:00+02:00')
      expect(described_class.parse_datetime('05/13/2024 10:30:15 +1400', time_zone: 'Europe/Berlin'))
        .to eq(DateTime.new(2024, 5, 13, 10, 30, 15, '+14:00'))
    end

    it 'does not swap an impossible or yearless day and month', :aggregate_failures do
      expect(described_class.parse_datetime('13/13/2024', time_zone: nil)).to be_nil
      expect(described_class.parse_datetime('13/45', time_zone: nil)).to be_nil
    end

    it 'keeps strict ISO timestamps with fraction and offset past the string gate', :aggregate_failures do
      ['2024-05-10T08:30:00.000+02:00', '2024-05-10 08:30:00 +02:00'].each do |text|
        expect(described_class.parse_datetime(text, time_zone: nil).iso8601).to eq('2024-05-10T08:30:00+02:00')
      end
    end

    it 'reads dates the string gate lets through', :aggregate_failures do
      ['10 MAY 2024', 'Fri, 10 May 2024 08:30:00 +0200', '2024-05-10 08:30 UTC', 'on 10.05.2024', 'AFP | 10 May 2024',
       '10 May 2024 10:00 EDT | Updated', 'USD 2024-05-10', 'AFP 10.05.2024'].each do |text|
        expect(described_class.parse_datetime(text, time_zone: nil)&.to_date).to eq(Date.new(2024, 5, 10)), text
      end
    end

    it 'reads a yearless or dayless English month date', :aggregate_failures do
      expect(described_class.parse_datetime('Jan 1', time_zone: nil).to_date).to eq(Date.new(Date.today.year, 1, 1))
      expect(described_class.parse_datetime('November 2025', time_zone: nil).to_date).to eq(Date.new(2025, 11, 1))
    end

    it 'cuts text to 52 characters before the gate', :aggregate_failures do
      expect(described_class.parse_datetime("#{'x' * 42}2024-05-10", time_zone: nil)&.to_date)
        .to eq(Date.new(2024, 5, 10))
      expect(described_class.parse_datetime("#{'x' * 49}2024-05-10", time_zone: nil)).to be_nil
    end

    {
      'a bare time' => '10:30',
      'a bare time with seconds' => '10:30:15 2024-05-10',
      'a lone year' => 'since 2024',
      'too few digits' => 'No. 7 of 9',
      'a month name without digits' => 'May',
      'too many digits' => '2024-05-10 1234567890123',
      'a price' => '$ 2024-05-10',
      'a pound price' => '£2024-05-10',
      'a currency code before an amount' => 'USD 1,000 2024-05-10',
      'a currency code after an amount' => '2024-05-10 9.99 EUR',
      'a phone prefix' => 'call +49 2024-05-10',
      'a three-digit group' => '2024-05-10 room 123 A',
      'a postcode' => '10115 Berlin 2024-05-10',
      'a URL' => 'https 2024-05-10',
      'an FTP URL' => 'ftp 2024-05-10',
      'an SFTP URL' => 'sftp 2024-05-10',
      'a domain' => 'example.com/2024-05-10',
      'an IBAN word' => 'IBAN 2024-05-10',
      'an IBAN prefix' => 'DE89 2024-05-10',
      'a registered mark' => 'Brand® 2024-05-10'
    }.each do |label, text|
      it "rejects #{label} at the string gate" do
        expect(described_class.parse_datetime(text, time_zone: nil)).to be_nil
      end
    end

    it 'accepts text of exactly the maximum length' do
      max = Html2rss::Article::PublishedAt::MAX_CHARS
      expect(described_class.parse_datetime("2024-07-12#{' ' * (max - 10)}", time_zone: nil)).not_to be_nil
    end
  end

  describe '.earliest' do
    it 'reads data strings only when no datetime string parses', :aggregate_failures do
      expect(described_class.earliest(['2026-11-12T14:30:00Z'], data_strings: ['2026-11-01']).to_s)
        .to eq('2026-11-12T14:30:00+00:00')
      expect(described_class.earliest(['soon'], data_strings: %w[2026-11-03 2026-11-01 junk]))
        .to eq(DateTime.new(2026, 11, 1))
    end

    it 'keeps a parseable datetime over a data date, with or without data', :aggregate_failures do
      expect(described_class.earliest(['2026-11-12T10:00:00Z'], data_strings: ['2026-10-01T00:00:00Z']).to_s)
        .to eq('2026-11-12T10:00:00+00:00')
      expect(described_class.earliest(['2026-11-12T10:00:00Z']).to_s).to eq('2026-11-12T10:00:00+00:00')
      expect(described_class.earliest([])).to be_nil
    end

    it 'gives nil for the data values of a non-ISO data-date alone', :aggregate_failures do
      %w[1234567890 20260101].each do |value|
        expect(described_class.earliest([], data_strings: described_class.data_values({ 'data-date' => value })))
          .to be_nil
      end
    end

    it 'reads a naive data string in the channel time zone and drops an unparseable one', :aggregate_failures do
      expect(described_class.earliest([], data_strings: %w[2026-11-01 junk], time_zone: 'Europe/Berlin').to_s)
        .to eq('2026-11-01T00:00:00+01:00')
      expect(described_class.earliest([], data_strings: ['junk'])).to be_nil
    end

    it 'returns the earliest parseable datetime' do
      values = ['2026-03-28T12:00:00Z', 'not-a-date', '2026-01-01T00:00:00Z']
      expect(described_class.earliest(values)).to eq(DateTime.parse('2026-01-01T00:00:00Z'))
    end

    it 'parses date-shaped leftover lines in the channel time zone', :aggregate_failures do
      result = described_class.earliest([], leftover_lines: ['12 March 2024 - News article'],
                                            time_zone: 'Europe/Berlin')

      expect(result.to_date).to eq(Date.new(2024, 3, 12))
      expect(result.zone).to eq('+01:00')
    end

    it 'does not parse long teaser lines as dates' do
      teaser = "On 12 March 2024 the company ordered additional dual-fuel vessels for the Asia route #{'word ' * 40}"
      expect(described_class.earliest([], leftover_lines: [teaser])).to be_nil
    end

    it 'picks standard time when the local clock time is ambiguous', :aggregate_failures do
      result = described_class.earliest(['2024-10-27T02:30:00'], time_zone: 'Europe/Berlin')

      expect(result).to be_a(DateTime)
      expect(result.zone).to eq('+01:00')
      expect(result.hour).to eq(2)
      expect(result.min).to eq(30)
    end

    it 'falls back to UTC when the local clock time does not exist', :aggregate_failures do
      result = described_class.earliest(['2024-03-31T02:30:00'], time_zone: 'Europe/Berlin')

      expect(result).to be_a(DateTime)
      expect(result.zone).to eq('+00:00')
      expect(result.hour).to eq(2)
      expect(result.min).to eq(30)
    end
  end

  describe '.date_core' do
    it 'strips a known type-chip suffix after a dash', :aggregate_failures do
      expect(described_class.date_core('12 March 2024 - News article')).to eq('12 March 2024')
      expect(described_class.date_core('12 March 2024 – Press release')).to eq('12 March 2024')
      expect(described_class.date_core('12 March 2024 — News')).to eq('12 March 2024')
    end

    it 'leaves lines without a type-chip suffix unchanged' do
      expect(described_class.date_core('12 March 2024 - something else'))
        .to eq('12 March 2024 - something else')
    end
  end

  describe '.date_shaped?' do
    it 'reads a digitless line without peeling or matching date shapes', :aggregate_failures do
      allow(described_class).to receive(:date_core).and_call_original

      expect(described_class.date_shaped?('Press releases')).to be(false)
      expect(described_class.date_shaped?(nil)).to be(false)
      expect(described_class).not_to have_received(:date_core)
      expect(described_class.date_shaped?('2024-03-12')).to be(true)
    end

    it 'accepts whole-line date shapes', :aggregate_failures do
      expect(described_class.date_shaped?('2024-03-12')).to be(true)
      expect(described_class.date_shaped?('2024-03-12T12:00:00Z')).to be(true)
      expect(described_class.date_shaped?('12/03/2024')).to be(true)
      expect(described_class.date_shaped?('12 March 2024')).to be(true)
      expect(described_class.date_shaped?('March 12, 2024')).to be(true)
    end

    it 'accepts a date with a type-chip suffix' do
      expect(described_class.date_shaped?('12 March 2024 - News article')).to be(true)
    end

    it 'normalizes unicode space before matching' do
      expect(described_class.date_shaped?("12\u00A0March\u00A02024")).to be(true)
    end

    it 'rejects teasers and space-padded junk', :aggregate_failures do
      expect(described_class.date_shaped?('On 12 March 2024 the company ordered vessels')).to be(false)
      expect(described_class.date_shaped?("a#{' ' * 10_000}")).to be(false)
      expect(described_class.date_shaped?("a - #{'  ' * 5_000}")).to be(false)
    end

    it 'accepts a pipe date with spaced comma and clock zone' do
      expect(described_class.date_shaped?('August 06 , 2026 | 13:00 PM Europe/Amsterdam')).to be(true)
    end

    it 'rejects a clock plus teaser after a date separator', :aggregate_failures do
      expect(described_class.date_shaped?('12 March 2024 - 10:00 Team announces a new reactor design'))
        .to be(false)
      expect(described_class.date_shaped?('12 March 2024 | 10:00 Team announces a new reactor design'))
        .to be(false)
    end

    it 'accepts a leading type-chip date with juli' do
      expect(described_class.date_shaped?('Press release • 16 juli, 2026')).to be(true)
    end
  end

  describe '.date_core pipe clock and chip fragments' do
    it 'keeps the calendar day from a pipe clock line' do
      expect(described_class.date_core('August 06 , 2026 | 13:00 PM Europe/Amsterdam'))
        .to match(/August 06\s*,?\s*2026/)
    end
  end

  describe '.data_values' do
    it 'returns the machine date attributes', :aggregate_failures do
      raw = { 'data-published-at' => 'c', 'data-date-published' => 'a', 'data-id' => '1' }
      expect(described_class.data_values(raw)).to eq(%w[a c])
    end

    it 'takes the generic data-date only as an ISO 8601 timestamp', :aggregate_failures do
      expect(described_class.data_values({ 'data-date' => ' 2026-01-01T10:00:00Z ' }))
        .to eq([' 2026-01-01T10:00:00Z '])
      expect(described_class.data_values({ 'data-date' => '2026-01-01' })).to eq(['2026-01-01'])
      expect(described_class.data_values({ 'data-date' => '1234567890' })).to eq([])
      expect(described_class.data_values({ 'data-date' => '20260101' })).to eq([])
    end

    it 'returns nothing without matching attributes', :aggregate_failures do
      expect(described_class.data_values(nil)).to eq([])
      expect(described_class.data_values({})).to eq([])
      expect(described_class.data_values({ 'data-date-modified' => '2026-01-01' })).to eq([])
    end
  end
end
