# frozen_string_literal: true

require 'date'
require 'tzinfo'

module Html2rss
  class Article
    ##
    # Sole owner of "could this be a publication date": the string gate run before parsing, the epoch and
    # month-first readings, and the bounds every parsed instant must meet ({.plausible?}). {Article#published_at}
    # reads its value here; {AutoSource::ArticleRules::Date} composes the same steps with channel-zone
    # localization. The gate follows htmldate's +try_date_expr+ (Adrien Barbaresi, Apache-2.0): cut to
    # {MAX_SEGMENT_CHARS}, require 4-18 digits, then reject {DISCARD} shapes. A strict ISO 8601 timestamp skips
    # the gate, since its milliseconds and offset trip the digit and phone-number rules. Two-digit years get no
    # rule of their own: with a month name (+10 May 95+) Ruby reads 69-99 as 19xx and 00-68 as 20xx, and the
    # bounds reject the years where that differs from htmldate's 90 cutoff. An all-numeric two-digit-year date
    # is read day first ({DAY_FIRST_SHORT_YEAR}), as htmldate's +correct_year+ and +try_swap_values+ do.
    module PublishedAt
      # Earliest accepted instant.
      EARLIEST = DateTime.new(1995, 1, 1)
      # Days past today (UTC) a guessed date may fall on.
      GUESSED_DAYS_AHEAD = 1
      # Longer text is no date.
      MAX_CHARS = 128
      # Gate input is cut to this many characters.
      MAX_SEGMENT_CHARS = 52
      # Digit count a date expression must have.
      DIGITS = (4..18)
      # Digit count a date expression with an English month name must have: +Dec 8+ (current year) and
      # +November 2026+ (its first day) are dates; curated selectors yield both.
      NAMED_DIGITS = (1..18)
      # An English month name or abbreviation, as +DateTime.parse+ reads it.
      MONTH_NAME = /\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)/i
      # A whole value of day, month and two-digit year split by one dot or slash kind (+13/05/24+, +01.02.24+),
      # optionally followed by a time. Version strings (+Python 3.12.10+) are no whole match.
      DAY_FIRST_SHORT_YEAR = %r{
        \A (?<day>\d{1,2}) (?<sep>[./]) (?<month>\d{1,2}) \k<sep> (?<year>\d{2})
        (?<time>[ ]\d{1,2}:\d{2}(?::\d{2})?)? \z
      }x
      # Fields that name the date by themselves, so Ruby needs no reference day to complete them.
      SELF_DATED = %i[year cwyear].freeze
      # Unix epoch seconds (10 digits) or milliseconds (13 digits).
      EPOCH = /\A\d{10}(?:\d{3})?\z/
      # Machine timestamp: +YYYY-MM-DD+ with optional time, fraction and offset.
      ISO_TIMESTAMP = /\A\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)? ?(?:Z|[+-]\d{2}:?\d{2})?)?\z/i
      # A money amount: thousands groups (+1,000+) or two decimals (+9.99+), not part of a longer number.
      AMOUNT = /(?<![\d.,])\d{1,3}(?:(?:[.,]\d{3})+(?:[.,]\d{2})?|[.,]\d{2})(?![.,]?\d)/
      # htmldate's DISCARD_PATTERNS: bare times, lone years (unless beside a {MONTH_NAME}), prices, phone
      # numbers, IPs, postcodes, URLs, IBANs. Its currency-code rule (any three capitals) is narrowed to a
      # code beside an {AMOUNT}, so time zones (+EDT+), agencies (+AFP |+) and +10 MAY 2024+ pass.
      DISCARD = Regexp.union(
        /\A\d{2}:\d{2}(?: |:|\z)/,
        /\A(?!.*#{MONTH_NAME})\D*\d{4}\D*\z/o,
        /[$€¥Ұ£¢₽₱฿#₹®]/,
        /(?<![A-Z])[A-Z]{3} ?#{AMOUNT}/o,
        /#{AMOUNT} ?[A-Z]{3}(?![A-Z])/o,
        /(?:\A|\D)(?:\+\d{2}|\d{3}|\d{5})\D/,
        /ftps?|https?|sftp/,
        /\.(?:com|net|org|info|gov|edu|de|fr|io)\b/,
        /IBAN|[A-Z]{2}\d{2}/
      )

      class << self
        ##
        # The one parse pipeline: length cut, epoch or gated reading, zone, bounds.
        # @param value [String, Time, DateTime, nil] raw publication timestamp
        # @param guessed [Boolean] whether core guessed the date ({.plausible?})
        # @param time_zone [String, nil] channel time zone for a naive value (nil reads as UTC)
        # @param now [Time] the current time: it gives a date without a year its year and bounds a guessed date.
        #   The extraction kernel passes its own; the default reads the system clock.
        # @return [DateTime, nil] the instant within the bounds; an epoch is read as UTC
        def parse(value, guessed:, time_zone: nil, now: Time.now)
          return if value.to_s.length > MAX_CHARS

          text = value.to_s.strip
          parsed = epoch(text) || zoned(segment(text), time_zone, now)
          parsed if parsed && plausible?(parsed, guessed:, now:)
        end

        ##
        # @param datetime [DateTime] wall-clock time
        # @param time_zone [String, nil] channel time zone (blank reads as UTC)
        # @return [DateTime] +datetime+'s wall clock in +time_zone+; a time skipped by a DST change reads as UTC
        def localize(datetime, time_zone)
          at_local(timezone_for(time_zone), datetime)
        rescue TZInfo::PeriodNotFound
          at_local(TZInfo::Timezone.get('UTC'), datetime)
        end

        ##
        # @param string [String] stripped raw date text
        # @return [String, nil] the gated segment to parse, or nil when the text cannot hold a date
        def segment(string)
          return string if string.match?(ISO_TIMESTAMP)

          cut = string[0, MAX_SEGMENT_CHARS]
          digits = cut.match?(MONTH_NAME) ? NAMED_DIGITS : DIGITS
          cut if digits.cover?(cut.count('0-9')) && !cut.match?(DISCARD)
        end

        ##
        # @param string [String] stripped raw date text
        # @return [DateTime, nil] the UTC instant of a 10-digit (seconds) or 13-digit (milliseconds) epoch
        def epoch(string)
          return unless string.match?(EPOCH)

          Time.at(0, string.ljust(13, '0').to_i, :millisecond, in: 'UTC').to_datetime
        end

        ##
        # @param segment [String, nil] gated text ({.segment})
        # @yieldreturn [::Date] the day a partial date is completed from (default: today in UTC): Ruby would take
        #   the system date, so a date without a year is built from this day instead. Read only for such a date.
        # @return [DateTime, nil] the parsed date, a day-first two-digit-year date ({DAY_FIRST_SHORT_YEAR}), or a
        #   month-first date (+05/13/2024+) whose month read above 12 is the day; offsets are kept, naive values
        #   come back as UTC; nil for a week-day or week-number shape, which names no day on its own
        def read(segment, &today)
          return unless segment

          text = day_first(segment) || segment
          complete(DateTime._parse(text), text, today || -> { utc_today })
        rescue ::Date::Error
          month_first(DateTime._parse(segment))
        end

        ##
        # A date the publisher states (a config selector, a native feed item) may lie ahead: event listings and
        # scheduled items carry one. A date core guesses (listing text, page markup, a URL path) may not: it
        # ends {GUESSED_DAYS_AHEAD} days after today (UTC), which covers a naive local date in every zone
        # east of UTC without zone logic.
        # @param datetime [DateTime] parsed instant
        # @param guessed [Boolean] whether core guessed the date rather than the publisher stating it
        # @param now [Time] the current time
        # @return [Boolean] whether +datetime+ is on or after {EARLIEST} and, when guessed, before the end of
        #   tomorrow (UTC)
        def plausible?(datetime, guessed:, now: Time.now)
          return false if datetime < EARLIEST
          return true unless guessed

          limit = utc_today(now) + GUESSED_DAYS_AHEAD + 1
          datetime < DateTime.new(limit.year, limit.month, limit.day)
        end

        # @param now [Time] the current time (the system clock by default)
        # @return [::Date] +now+'s calendar day in UTC
        def utc_today(now = Time.now) = now.getutc.to_date

        private

        def zoned(segment, time_zone, now)
          parsed = read(segment) { timezone_for(time_zone).to_local(now).to_date }
          parsed && naive?(segment) ? localize(parsed, time_zone) : parsed
        end

        # Ruby completes a partial date from the system date; the same completion is read here from +today+.
        def complete(fields, text, today)
          return DateTime.parse(text) if fields.keys.intersect?(SELF_DATED)
          return unless (day = reference_day(fields, today.call))

          hour, min, sec = fields.values_at(:hour, :min, :sec).map(&:to_i)
          DateTime.new(day.year, day.month, day.day, hour, min, sec + fields.fetch(:sec_fraction, 0),
                       Rational(fields[:offset].to_i, 86_400))
        end

        # A day of the year, a month and day, or a day alone takes what it lacks from the year and month of
        # +today+; a time alone is +today+; a month alone is its first day.
        def reference_day(fields, today)
          if fields.key?(:yday)
            ::Date.ordinal(today.year, fields.fetch(:yday))
          elsif fields.key?(:mon) || fields.key?(:mday)
            ::Date.new(today.year, fields.fetch(:mon, today.month), fields.fetch(:mday, 1))
          elsif fields.key?(:hour)
            today
          end
        end

        # Naive unless the parser resolved a real offset: unknown words ("Uhr", "ET") leave it nil, and a
        # single-letter military zone other than Z ("h") is a stray letter, not a zone.
        def naive?(string)
          parsed = DateTime._parse(string)
          zone = parsed[:zone]
          parsed[:offset].nil? || (zone.length == 1 && !zone.casecmp?('z'))
        end

        # A local time that occurs twice (DST fall-back) reads as standard time (+dst+ false).
        def at_local(timezone, datetime)
          timezone.local_datetime(datetime.year, datetime.month, datetime.day,
                                  datetime.hour, datetime.min, datetime.sec, 0, false)
        end

        # Blank reads as UTC; the config validator rejects unknown identifiers before runtime.
        def timezone_for(time_zone)
          identifier = time_zone.to_s
          TZInfo::Timezone.get(identifier.empty? ? 'UTC' : identifier)
        end

        # ISO +YYYY-MM-DD+ (and time) of a whitespace-collapsed {DAY_FIRST_SHORT_YEAR} value, else nil; a month
        # above 12 is swapped with the day (htmldate's +try_swap_values+; a day above 12 as well leaves no valid
        # date either way), and a year of 90 or above reads as 19xx, below it as 20xx (its +correct_year+).
        def day_first(segment)
          match = DAY_FIRST_SHORT_YEAR.match(segment.split.join(' '))
          return unless match

          day, month, year = match.values_at(:day, :month, :year).map(&:to_i)
          day, month = month, day if month > 12
          year += year >= 90 ? 1900 : 2000
          format('%<year>04d-%<month>02d-%<day>02d%<time>s', year:, month:, day:, time: match[:time])
        end

        # Swaps day and month of a date DateTime.parse rejected. Only a month above 12 can yield a valid
        # swap: a month of 1-12 failed on a day above 28 (no month then) or on its time, which still fails.
        # A missing part reads as 0, which is no valid date or falls outside the bounds.
        def month_first(parts)
          DateTime.new(*parts.values_at(:year, :mday, :mon, :hour, :min, :sec).map { _1 || 0 },
                       Rational(parts[:offset].to_i, 86_400))
        rescue ::Date::Error
          nil
        end
      end
    end
  end
end
