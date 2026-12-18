# frozen_string_literal: true

require 'date'

module Html2rss
  class Article
    module PublishedAt
      ##
      # Completes a date the text leaves partial from a reference day, where Ruby would take the system date.
      module PartialDate
        # Fields that name the date by themselves, so Ruby needs no reference day to complete them.
        SELF_DATED = %i[year cwyear].freeze

        class << self
          ##
          # @param fields [Hash{Symbol => Object}] +DateTime._parse+ of +text+
          # @param text [String] the gated date text
          # @param today [#call] gives the reference day, read only when +text+ lacks one
          # @return [DateTime, nil] the completed instant; nil for a week-day or week-number shape, which names no
          #   day on its own
          # @raise [::Date::Error] when the fields name no real day
          def complete(fields, text, today)
            return DateTime.parse(text) if fields.keys.intersect?(SELF_DATED)
            return unless (day = reference_day(fields, today.call))

            hour, min, sec = fields.values_at(:hour, :min, :sec).map(&:to_i)
            DateTime.new(day.year, day.month, day.day, hour, min, sec + fields.fetch(:sec_fraction, 0),
                         Rational(fields[:offset].to_i, 86_400))
          end

          private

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
        end
      end
    end
  end
end
