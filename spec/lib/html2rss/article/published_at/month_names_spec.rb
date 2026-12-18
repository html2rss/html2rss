# frozen_string_literal: true

RSpec.describe Html2rss::Article::PublishedAt::MonthNames do
  months = {
    de: %w[Januar Februar März April Mai Juni Juli August September Oktober November Dezember],
    fr: %w[janvier février mars avril mai juin juillet août septembre octobre novembre décembre],
    es: %w[enero febrero marzo abril mayo junio julio agosto septiembre octubre noviembre diciembre],
    it: %w[gennaio febbraio marzo aprile maggio giugno luglio agosto settembre ottobre novembre dicembre],
    nl: %w[januari februari maart april mei juni juli augustus september oktober november december],
    pt: %w[janeiro fevereiro março abril maio junho julho agosto setembro outubro novembro dezembro],
    sv: %w[januari februari mars april maj juni juli augusti september oktober november december],
    da: %w[januar februar marts april maj juni juli august september oktober november december],
    pl: %w[stycznia lutego marca kwietnia maja czerwca lipca sierpnia września października listopada grudnia]
  }
  # Stand-alone Polish forms and the abbreviations that differ from English prefixes.
  nominative_pl = %w[styczeń luty marzec kwiecień maj czerwiec lipiec sierpień wrzesień październik listopad grudzień]

  describe 'every month of every language' do
    months.each do |language, names|
      names.each_with_index do |name, index|
        ["15. #{name}", "#{name.upcase} 15,", "15 de #{name} de", "15 #{name.downcase}"].each do |form|
          it "reads #{language} #{form} 2026" do
            expect(Html2rss::Article::PublishedAt.parse("#{form} 2026", guessed: false))
              .to eq(Time.utc(2026, index + 1, 15).to_datetime)
          end
        end
      end
    end

    nominative_pl.each_with_index do |name, index|
      it "reads Polish stand-alone #{name}" do
        expect(Html2rss::Article::PublishedAt.parse("15 #{name} 2026", guessed: false))
          .to eq(Time.utc(2026, index + 1, 15).to_datetime)
      end
    end
  end

  describe '.localize' do
    it 'keeps a text that already holds a month and a day', :aggregate_failures do
      expect(described_class.localize('2026-10-30 Mai')).to eq '2026-10-30 Mai'
      expect(described_class.localize('Oct 30 Set 2026')).to eq 'Oct 30 Set 2026'
    end

    ['Mai 10/30/2026', 'Von Okt 10/30/2026', '10/30/2026 Mai', '30.10.2026 Mai',
     '2026-10-30 Mai', 'Oct 30 Set 2026'].each do |text|
      it "keeps the date of #{text}" do
        expect(Html2rss::Article::PublishedAt.parse(text, guessed: false).iso8601).to eq '2026-10-30T00:00:00+00:00'
      end
    end

    it 'translates when the month word stands without a day', :aggregate_failures do
      expect(described_class.localize('15 de mar de 2026')).to eq '15 mar 2026'
      expect(Html2rss::Article::PublishedAt.parse('Mai Tai 2026',
                                                  guessed: false).iso8601).to eq '2026-05-01T00:00:00+00:00'
    end

    it 'reads Jänner and 1er', :aggregate_failures do
      expect(Html2rss::Article::PublishedAt.parse('Jänner 5, 2026',
                                                  guessed: false).iso8601).to eq '2026-01-05T00:00:00+00:00'
      expect(Html2rss::Article::PublishedAt.parse('1er février 2026',
                                                  guessed: false).iso8601).to eq '2026-02-01T00:00:00+00:00'
    end
  end

  describe '.dated?' do
    it 'is true or false for a numeric date, a month and a day, and anything else', :aggregate_failures do
      expect(described_class.dated?('30.10.2026', {})).to be true
      expect(described_class.dated?('x', { mday: 3, mon: 10 })).to be true
      expect(described_class.dated?('x', { mday: 3, mon: 20 })).to be false
      expect(described_class.dated?('x', { mon: 10 })).to be false
    end
  end

  describe '.reading' do
    it 'returns a dated text and its components as they are' do
      expect(described_class.reading('Mai 2026-10-30')).to eq ['Mai 2026-10-30', { year: 2026, mon: 10, mday: 30 }]
    end

    it 'returns an English text with its components', :aggregate_failures do
      expect(described_class.reading('30. Oktober 2026')).to eq ['30. October 2026', { year: 2026, mon: 10, mday: 30 }]
      expect(described_class.reading('2026-10-30 Mai').first).to eq '2026-10-30 Mai'
    end

    it 'returns no components for an unknown month word' do
      expect(described_class.reading('30. Foobar 2026')).to eq ['30. Foobar 2026', {}]
    end
  end

  describe '.translate' do
    {
      '15 Okt. 2026' => '15 October 2026',
      '15 okt 2026' => '15 October 2026',
      '5 sept. 2026' => '5 September 2026',
      '3 set 2026' => '3 September 2026',
      '3. out. 2026' => '3. October 2026',
      '12 déc. 2026' => '12 December 2026',
      '1 Mär 2026' => '1 March 2026',
      '3 SET 2026' => '3 September 2026',
      'Mai. 2026' => 'May 2026',
      'MAI. 2026' => 'May 2026',
      'Lis 2026' => 'Lis 2026',
      'Sie sagt set 5 mai' => 'Sie sagt set 5 May',
      'Foo. mai 2026' => 'Foo. May 2026',
      'Foo. 2026' => 'Foo. 2026',
      '15 de octubre de 2026' => '15 October 2026',
      '15 de octubre de 2026 y 3 de mayo' => '15 October 2026 y 3 May',
      'octubre de 2026 mayo de 2025' => 'October 2026 May 2025',
      '3 set 2026 e 4 out 2025' => '3 September 2026 e 4 October 2025',
      '1er janvier 2026' => '1 January 2026',
      '1er janvier au 1er février' => '1 January au 1 February',
      '21er janvier 2026' => '21er January 2026',
      'okt 15, 2026' => 'October 15, 2026'
    }.each do |input, output|
      it "rewrites #{input}" do
        expect(described_class.translate(input)).to eq output
      end
    end

    it 'returns the same object for text without a candidate word', :aggregate_failures do
      ['15 October 2026', '2 days ago', '2026-10-30'].each do |text|
        expect(described_class.translate(text)).to be text
        expect(described_class.localize(text)).to be text
      end
    end

    it 'leaves English, numeric and non-date text untouched', :aggregate_failures do
      ['15 October 2026', 'Oct 15, 2026', '2026-10-15', '15.10.2026', 'Check out 2026 plans',
       'Sie sagt set 5'].each do |text|
        expect(described_class.translate(text)).to eq text
      end
    end

    it 'translates whole words only' do
      expect(described_class.translate('Maiskolben Maiskolben 2026')).to eq 'Maiskolben Maiskolben 2026'
    end

    it 'keeps every spelling under one month' do
      expect(described_class::LOOKUP.size).to eq(described_class::TABLE.values.sum(&:size))
    end
  end
end
