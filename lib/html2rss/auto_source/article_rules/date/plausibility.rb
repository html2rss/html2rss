# frozen_string_literal: true

require 'date'

module Html2rss
  class AutoSource
    module ArticleRules
      module Date
        ##
        # Sole owner of "could this be a publication date": the string gate run before parsing, the epoch and
        # month-first readings, and the bounds every parsed instant must meet. The gate follows htmldate's
        # +try_date_expr+ (Adrien Barbaresi, Apache-2.0): cut to {MAX_SEGMENT_CHARS}, require 4-18 digits, then
        # reject {DISCARD} shapes. A strict ISO 8601 timestamp skips the gate, since its milliseconds and offset
        # trip the digit and phone-number rules. Two-digit years need no rule of their own: Ruby reads 69-99 as
        # 19xx and 00-68 as 20xx, and the bounds reject the years where that differs from htmldate's 90 cutoff.
        module Plausibility
          # Earliest year accepted as a publication year.
          EARLIEST_YEAR = 1995
          # Earliest accepted instant.
          EARLIEST = DateTime.new(EARLIEST_YEAR, 1, 1)
          # Gate input is cut to this many characters.
          MAX_SEGMENT_CHARS = 52
          # Digit count a date expression must have.
          DIGITS = (4..18)
          # Unix epoch seconds (10 digits) or milliseconds (13 digits).
          EPOCH = /\A\d{10}(?:\d{3})?\z/
          # Machine timestamp: +YYYY-MM-DD+ with optional time, fraction and offset.
          ISO_TIMESTAMP = /\A\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?)?\z/i
          # Upper-case three-letter words that are dates or unambiguous zones, never currency codes.
          DATE_WORDS = 'JAN|FEB|MAR|APR|MAY|JUN|JUL|AUG|SEP|OCT|NOV|DEC|MON|TUE|WED|THU|FRI|SAT|SUN|GMT|UTC'
          # htmldate's DISCARD_PATTERNS: bare times, lone years, prices, phone numbers, IPs, postcodes, URLs,
          # IBANs. Its currency-code rule exempts {DATE_WORDS}, so +10 MAY 2024+ still parses.
          DISCARD = Regexp.union(
            /\A\d{2}:\d{2}(?: |:|\z)/,
            /\A\D*\d{4}\D*\z/,
            /[$€¥Ұ£¢₽₱฿#₹®]/,
            /(?<![A-Z])(?!(?:#{DATE_WORDS})[^A-Z])[A-Z]{3}[^A-Z]/o,
            /(?:\A|\D)(?:\+\d{2}|\d{3}|\d{5})\D/,
            /ftps?|https?|sftp/,
            /\.(?:com|net|org|info|gov|edu|de|fr|io)\b/,
            /IBAN|[A-Z]{2}\d{2}/
          )

          class << self
            ##
            # @param string [String] stripped raw date text
            # @return [String, nil] the gated segment to parse, or nil when the text cannot hold a date
            def segment(string)
              return string if string.match?(ISO_TIMESTAMP)

              cut = string[0, MAX_SEGMENT_CHARS]
              cut if DIGITS.cover?(cut.count('0-9')) && !cut.match?(DISCARD)
            end

            ##
            # @param string [String] stripped raw date text
            # @return [DateTime, nil] the UTC instant of a 10-digit (seconds) or 13-digit (milliseconds) epoch
            def epoch(string)
              return unless string.match?(EPOCH)

              seconds = string.length == 13 ? Rational(string.to_i, 1000) : string.to_i
              Time.at(seconds, in: 'UTC').to_datetime
            end

            ##
            # @param segment [String, nil] gated text ({.segment})
            # @return [DateTime, nil] the parsed date, or a month-first date (+05/13/2024+) whose month read above
            #   12 is the day; offsets are kept, naive values come back as UTC
            def read(segment)
              return unless segment

              DateTime.parse(segment, limit: Date::MAX_DATE_CHARS)
            rescue ::Date::Error
              month_first(DateTime._parse(segment, limit: Date::MAX_DATE_CHARS))
            end

            ##
            # @param datetime [DateTime] parsed instant
            # @return [Boolean] whether +datetime+ falls between {EARLIEST} and the end of today (UTC)
            def plausible?(datetime)
              tomorrow = Date.local_today(time_zone: 'UTC') + 1
              datetime >= EARLIEST && datetime < DateTime.new(tomorrow.year, tomorrow.month, tomorrow.day)
            end

            private

            def month_first(parts)
              year, month, day = parts.values_at(:year, :mon, :mday)
              return unless year && month.to_i > 12

              DateTime.new(year, day, month, *parts.values_at(:hour, :min, :sec).map(&:to_i),
                           Rational(parts.fetch(:offset, 0), 86_400))
            rescue ::Date::Error
              nil
            end
          end
        end
      end
    end
  end
end
