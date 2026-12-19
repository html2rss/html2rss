# frozen_string_literal: true

require 'date'

module Html2rss
  module Html
    ##
    # Sole owner of the HTML Standard's date and time microsyntaxes (section 2.3.5, "Dates and times"), the
    # grammar of the +datetime+ attribute of +<time>+, +<ins>+ and +<del>+ ({ELEMENTS}). A value is read as
    # written: no surrounding whitespace, no lenient guess ("2019-7-1", "July 1 2019", an epoch and a padded value
    # are invalid). When the attribute is invalid, the element's visible text is the date source ({.reading}); the
    # text is parsed by its consumer.
    module DatetimeValue
      # ASCII whitespace of the HTML spec, as allowed around the components of a human-readable duration.
      SPACE = "[ \t\n\f\r]"
      # Four or more digits (the range check follows).
      YEAR = /(?<year>\d{4,})/
      # Two digits of a month.
      MONTH = /(?<month>\d{2})/
      # Two digits of a day.
      DAY = /(?<day>\d{2})/
      # Hours and minutes, optional seconds, and a fraction of one to three digits after seconds.
      TIME = /(?<hour>\d{2}):(?<minute>\d{2})(?::(?<second>\d{2})(?:\.\d{1,3})?)?/
      # +Z+ or a signed hour and minute offset, the colon optional.
      OFFSET = /(?:Z|[+-](?<offset_hour>\d{2}):?(?<offset_minute>\d{2}))/
      # A date and a time, apart by +T+ or one space.
      DATE_TIME = /#{YEAR}-#{MONTH}-#{DAY}[T ]#{TIME}/
      # A week-year and week number.
      WEEK = /\A#{YEAR}-W(?<week>\d{2})\z/
      # An ISO 8601 style duration of days and a time of hours, minutes and seconds; months are no duration.
      ISO_DURATION = /\AP(?=\d|T\d)(?:\d+D)?(?:T(?=\d)(?:\d+H)?(?:\d+M)?(?:\d+(?:\.\d{1,3})?S)?)?\z/
      # One component of a human-readable duration: an amount and a unit, ASCII whitespace around.
      DURATION_COMPONENT = /\G#{SPACE}*(?<amount>\d+)(?:\.(?<fraction>\d{1,3}))?#{SPACE}*(?<unit>[wdhms])#{SPACE}*/i

      # The elements whose +datetime+ attribute the HTML Standard defines; on any other element it is no date.
      ELEMENTS = %w[time ins del].freeze

      # Microsyntaxes that name one calendar day or instant: the only kinds read as a publication date.
      DATED = %i[date local_datetime global_datetime week].freeze

      # The pattern of each microsyntax, matched whole, in the order {.kind} tries them; each has a range check.
      GRAMMARS = {
        global_datetime: /\A#{DATE_TIME}#{OFFSET}\z/,
        local_datetime: /\A#{DATE_TIME}\z/,
        date: /\A#{YEAR}-#{MONTH}-#{DAY}\z/,
        month: /\A#{YEAR}-#{MONTH}\z/,
        yearless_date: /\A(?:--)?#{MONTH}-#{DAY}\z/,
        time: /\A#{TIME}\z/,
        week: WEEK,
        year: /\A#{YEAR}\z/
      }.freeze

      # Largest value of each clock part: no leap second, so seconds end at 59.
      CLOCK_LIMITS = { hour: 23, minute: 59, second: 59, offset_hour: 23, offset_minute: 59 }.freeze

      class << self
        ##
        # @param string [String, nil] a +datetime+ attribute value
        # @return [Symbol, nil] the microsyntax the whole string is valid in (+:month+, +:date+, +:yearless_date+,
        #   +:time+, +:local_datetime+, +:global_datetime+, +:week+, +:year+ or +:duration+), nil when it is in none
        def kind(string)
          string = string.to_s
          found = GRAMMARS.find { |_, grammar| (match = grammar.match(string)) && in_range?(match) }&.first
          found || (:duration if duration?(string))
        end

        ##
        # The one rule for a +datetime+ attribute. On one of the {ELEMENTS} a valid date or date-time wins and
        # anything else (invalid, or valid but naming no day, such as a time, a year or a duration) leaves the
        # visible text; on any other element the attribute is no date and is returned as written.
        # @param node [#name] a Nokogiri or SST element carrying +attribute+
        # @param attribute [String, nil] the +datetime+ attribute value, as written
        # @yieldreturn [String, nil] the element's visible text, asked for only when +attribute+ is no date
        # @return [String, nil] +attribute+ when +node+ is no {ELEMENTS} element or it is a {DATED} kind, else the text
        def reading(node, attribute)
          return attribute unless ELEMENTS.include?(node.name.to_s)

          DATED.include?(kind(attribute)) ? attribute : yield
        end

        private

        def in_range?(match)
          names = match.names
          values = names.to_h { [_1.to_sym, match[_1].to_i] }
          valid_year?(values) && valid_month?(values) && valid_day?(values) && valid_clock?(values)
        end

        def valid_year?(values)
          values.fetch(:year, 1).positive? && (values[:week].nil? || (1..weeks_in(values[:year])).cover?(values[:week]))
        end

        def valid_month?(values)
          (1..12).cover?(values.fetch(:month, 1))
        end

        def valid_day?(values)
          return true unless values.key?(:day)

          ::Date.valid_date?(values.fetch(:year, 2000), values.fetch(:month), values.fetch(:day), ::Date::GREGORIAN)
        end

        def valid_clock?(values)
          CLOCK_LIMITS.all? { |part, max| values.fetch(part, 0) <= max }
        end

        # A week-year has 53 weeks when its 1 January is a Thursday, or a Wednesday in a leap year.
        def weeks_in(year)
          wday = ::Date.new(year, 1, 1, ::Date::GREGORIAN).wday
          wday == 4 || (wday == 3 && ::Date.gregorian_leap?(year)) ? 53 : 52
        end

        def duration?(string)
          string.match?(ISO_DURATION) || human_duration?(string)
        end

        # One or more components, each unit at most once and in any order; only seconds take a fraction.
        def human_duration?(string)
          units = []
          position = 0
          while (match = DURATION_COMPONENT.match(string, position))
            unit = match[:unit].downcase
            return false if units.include?(unit) || (match[:fraction] && unit != 's')

            units << unit
            position = match.end(0)
          end
          !units.empty? && position == string.length
        end
      end
    end
  end
end
