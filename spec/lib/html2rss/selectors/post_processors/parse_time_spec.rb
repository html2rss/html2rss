# frozen_string_literal: true

require 'tzinfo'

RSpec.describe Html2rss::Selectors::PostProcessors::ParseTime do
  it { expect(described_class).to be < Html2rss::Selectors::PostProcessors::Base }

  context 'with known time_zone' do
    {
      'America/New_York' => 'Mon, 01 Jul 2019 12:00:00 -0400',
      'Europe/London' => 'Mon, 01 Jul 2019 12:00:00 +0100',
      'Europe/Berlin' => 'Mon, 01 Jul 2019 12:00:00 +0200'
    }.each_pair do |time_zone, expected|
      it "parses in time_zone #{time_zone}" do
        ctx = Html2rss::Selectors::StepEnv.new(time_zone:)

        expect(described_class.new('2019-07-01 12:00', ctx).call).to eq expected
      end
    end
  end

  context 'with unknown time_zone' do
    it 'raises TZInfo::InvalidTimezoneIdentifier' do
      ctx = Html2rss::Selectors::StepEnv.new(time_zone: 'Foobar/Baz')

      expect { described_class.new('2019-07-01 12:00', ctx).call }.to raise_error(TZInfo::InvalidTimezoneIdentifier)
    end
  end

  context 'with nil time_zone' do
    it 'raises MissingOption' do
      ctx = Html2rss::Selectors::StepEnv.new(time_zone: nil)

      expect { described_class.new('2019-07-01 12:00', ctx).call }
        .to raise_error(Html2rss::Selectors::PostProcessors::MissingOption, 'time_zone cannot be nil or empty')
    end
  end

  context 'with empty time_zone' do
    it 'raises MissingOption' do
      ctx = Html2rss::Selectors::StepEnv.new(time_zone: '')

      expect { described_class.new('2019-07-01 12:00', ctx).call }
        .to raise_error(Html2rss::Selectors::PostProcessors::MissingOption, 'time_zone cannot be nil or empty')
    end
  end

  it 'does not mutate ENV TZ' do
    previous_tz = ENV.fetch('TZ', nil)
    ctx = Html2rss::Selectors::StepEnv.new(time_zone: 'Europe/Berlin')

    described_class.new('2019-07-01 12:00', ctx).call

    expect(ENV.fetch('TZ', nil)).to eq(previous_tz)
  end

  context 'with partial local timestamps' do
    let(:ctx) { Html2rss::Selectors::StepEnv.new(time_zone: 'Europe/Berlin') }

    it 'keeps seconds and drops fractional seconds', :aggregate_failures do
      expect(described_class.new('2019-07-01 12:00:30', ctx).call).to eq('Mon, 01 Jul 2019 12:00:30 +0200')
      expect(described_class.new('2019-07-01 12:00:30.5', ctx).call).to eq('Mon, 01 Jul 2019 12:00:30 +0200')
    end

    it 'defaults missing minutes and time of day to zero', :aggregate_failures do
      expect(described_class.new('2019-07-01 12:34', ctx).call).to eq('Mon, 01 Jul 2019 12:34:00 +0200')
      expect(described_class.new('2019-07-01', ctx).call).to eq('Mon, 01 Jul 2019 00:00:00 +0200')
    end
  end

  it 'rejects a source string without a date' do
    ctx = Html2rss::Selectors::StepEnv.new(time_zone: 'Europe/Berlin')

    expect { described_class.new('10:00', ctx).call }.to raise_error(ArgumentError, 'year must be an Integer')
  end

  context 'with non-English month names' do
    let(:ctx) { Html2rss::Selectors::StepEnv.new(time_zone: 'Europe/Berlin') }

    it 'translates a German month' do
      expect(described_class.new('30. Oktober 2026', ctx).call).to eq 'Fri, 30 Oct 2026 00:00:00 +0100'
    end

    it 'keeps an already dated text whatever month word stands beside it', :aggregate_failures do
      expect(described_class.new('Mai 2026-10-30 10:00', ctx).call).to eq 'Fri, 30 Oct 2026 10:00:00 +0100'
      expect(described_class.new('30/10/2026 Mai', ctx).call).to eq 'Fri, 30 Oct 2026 00:00:00 +0100'
    end

    it 'rejects an unknown month word with the existing error' do
      expect { described_class.new('30. Foobar 2026', ctx).call }
        .to raise_error(ArgumentError, 'year must be an Integer')
    end

    it 'reads a German time zone abbreviation beside the month' do
      expect(described_class.new('30. Oktober 2026 10:00 MEZ', ctx).call).to include('30 Oct 2026')
    end

    it 'rejects a weekday, day and year without a month' do
      expect { described_class.new('Sat 30 2026 10:00 EST', ctx).call }
        .to raise_error(ArgumentError, 'year must be an Integer')
    end
  end

  it 'completes two-digit years in the channel time_zone' do
    ctx = Html2rss::Selectors::StepEnv.new(time_zone: 'Europe/Berlin')

    expect(described_class.new('01 Jan 26 10:00', ctx).call).to eq('Thu, 01 Jan 2026 10:00:00 +0100')
  end

  it 'rejects a non-String time_zone without #empty? as InvalidType' do
    ctx = Html2rss::Selectors::StepEnv.new(time_zone: 42)

    expect { described_class.validate_args!('x', ctx) }
      .to raise_error(Html2rss::Selectors::PostProcessors::InvalidType, /`time_zone`/)
  end

  it 'rejects a non-String time_zone with the option name in the message' do
    ctx = Html2rss::Selectors::StepEnv.new(time_zone: ['Europe/Berlin'])

    expect { described_class.new('2019-07-01 12:00', ctx).call }
      .to raise_error(Html2rss::Selectors::PostProcessors::InvalidType, /`time_zone`/)
  end

  it 'exports the parse_time name and description', :aggregate_failures do
    fragment = Html2rss::Selectors::SchemaExport.for_post_processor(name: :parse_time, klass: described_class)

    expect(fragment.fetch(:properties).fetch(:name)).to eq(type: 'string', const: 'parse_time')
    expect(fragment.fetch(:description)).to eq(described_class::DESCRIPTION)
  end

  it 'uses a zone named in the source string instead of the channel time_zone' do
    ctx = Html2rss::Selectors::StepEnv.new(time_zone: 'Europe/Berlin')

    expect(described_class.new('2019-07-01 12:00 UTC', ctx).call).to eq('Mon, 01 Jul 2019 12:00:00 -0000')
  end

  it 'keeps an explicit offset from the source string' do
    ctx = Html2rss::Selectors::StepEnv.new(time_zone: 'Europe/Berlin')

    expect(described_class.new('2019-07-01 12:00:00 +0000', ctx).call)
      .to eq('Mon, 01 Jul 2019 12:00:00 +0000')
  end
end
