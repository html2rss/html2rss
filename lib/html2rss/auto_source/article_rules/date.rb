# frozen_string_literal: true

require 'date'

module Html2rss
  class AutoSource
    module ArticleRules
      ##
      # DOM-agnostic datetime aggregation for article published_at.
      module Date
        # An ASCII digit: every {DATE_SHAPES} entry needs one.
        DIGIT = /\d/
        # Optional type-chip / clock separators (ASCII/en/em dash, pipe, bullet).
        CHIP_SEPARATORS = [' - ', ' – ', ' — ', ' | ', ' • '].freeze
        # Whole-line date shapes after normalize (ISO, numeric, day-month, month-day).
        DATE_SHAPES = [
          /\A\d{4}-\d{1,2}-\d{1,2}(?:[T ]\d{1,2}:\d{2}(?::\d{2})?(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?)?\z/i,
          %r{\A\d{1,2}[./-]\d{1,2}[./-]\d{2,4}(?: \d{1,2}:\d{2}(?::\d{2})?)?\z},
          /\A\d{1,2}(?:er|\.)? (?:de )?\p{L}{3,12}\.?(?: de)?(?:\s*,)?\s*\d{4}(?: \d{1,2}:\d{2}(?::\d{2})?)?\z/i,
          /\A\p{L}{3,12}\.? \d{1,2}(?:\s*,)?\s*\d{4}(?: \d{1,2}:\d{2}(?::\d{2})?)?\z/i
        ].freeze
        # Item-level +data-*+ attributes that carry a machine publication date (ISO 8601 or epoch).
        DATA_ATTRS = %w[data-date-published data-published-at].freeze
        # The generic +data-date+ counts only as an ISO 8601 timestamp: a bare number there is no date.
        ISO_DATA_ATTR = 'data-date'
        # Most consecutive fragment lines read together as one date.
        MAX_RUN_LINES = 6

        class << self
          ##
          # @param datetime_strings [Array<String, nil>] {.datetimes} values
          # @param data_strings [Array<String>] {.data_values}; a fallback, read only when no
          #   +datetime_strings+ value parses
          # @param leftover_lines [Array<String>] leftover visible lines (already split)
          # @param time_zone [String] channel time zone for naive values
          # @return [DateTime, nil] earliest successfully parsed instant
          def earliest(datetime_strings, leftover_lines: [], time_zone: 'UTC', data_strings: [])
            values = Array(datetime_strings).filter_map { |value| parse_attr(value, time_zone:) }
            values = Array(data_strings).filter_map { |value| parse_attr(value, time_zone:) } if values.empty?
            date_runs(leftover_lines).each do |run|
              parsed = parse_line(run.join(' '), time_zone:)
              values << parsed if parsed
            end
            values.min
          end

          ##
          # @param nodes [Array<Html::SST::Node>] every node of one card, +<time>+ elements included
          # @return [Array<String>] the +datetime+ attribute of each node that has one. On a +time+, +ins+ or +del+
          #   it is read as the HTML Standard defines it ({Html::DatetimeValue}): a valid date as written; otherwise
          #   a +<time>+'s visible text (a +<time>+'s text is kept out of the leftover lines), else nothing. On any
          #   other element it is the raw value.
          def datetimes(nodes)
            nodes.filter_map do |node|
              attribute = node.attrs.datetime
              next attribute if attribute.nil? || !Html::DatetimeValue.applies_to?(node)

              Html::DatetimeValue.reading(attribute, (node.visible_text if node.name == :time))
            end
          end

          ##
          # @param raw [Hash{String => String}, nil] a node's kept raw attributes
          # @return [Array<String>] the values of its {DATA_ATTRS}, plus +data-date+ when ISO 8601;
          #   {.earliest} drops an unparseable or implausible one
          def data_values(raw)
            return [] unless raw

            iso = raw[ISO_DATA_ATTR]
            [*raw.values_at(*DATA_ATTRS), (iso if iso&.strip&.match?(Article::PublishedAt::ISO_TIMESTAMP))].compact
          end

          ##
          # @param lines [Array<String>] leftover visible lines
          # @return [Array<String>] +lines+ without the ones that read as a date, alone or scattered over
          #   consecutive fragment lines ("November", "25", ",", "2026")
          def without_dates(lines)
            used = date_runs(lines).flatten(1).map(&:object_id)
            Array(lines).reject { |line| used.include?(line.object_id) }
          end

          ##
          # @param date [::Date] calendar day
          # @param time_zone [String] channel time zone
          # @return [DateTime] midnight of +date+ in +time_zone+
          def at_midnight(date, time_zone:)
            Article::PublishedAt.localize(DateTime.new(date.year, date.month, date.day), time_zone)
          end

          ##
          # @param string [String] raw datetime text
          # @param time_zone [String, nil] channel time zone for a naive value (nil reads as UTC)
          # @return [DateTime, nil] parsed instant within the guessed-date bounds ({Article::PublishedAt}); naive
          #   values are read in +time_zone+. The text passes the gate first; an epoch is read as UTC.
          def parse_datetime(string, time_zone:) = Article::PublishedAt.parse(string, guessed: true, time_zone:)

          ##
          # @param line [String, nil]
          # @return [Boolean]
          def date_shaped?(line)
            return false unless line.to_s.match?(DIGIT) # every date shape holds a digit

            core = date_core(line)
            return false if core.empty? || core.length > Article::PublishedAt::MAX_CHARS

            DATE_SHAPES.any? { |shape| core.match?(shape) }
          end

          ##
          # @param line [String, nil]
          # @return [String]
          def date_core(line)
            normalized = normalize(line)
            CHIP_SEPARATORS.each do |sep|
              peeled = peel_separator(normalized, sep)
              return peeled if peeled
            end
            normalized
          end

          private

          def peel_separator(normalized, sep)
            idx = normalized.rindex(sep)
            return unless idx

            left = normalized[0, idx]
            right = normalized[(idx + sep.length)..]
            return left if type_chip?(right) || Article::Title.clock_piece?(right)

            right if type_chip?(left)
          end

          # A chip beside a date is peeled whatever the page language: a word that is no marker on a Chinese page
          # (+独自+) is still a type chip once a date stands next to it.
          def type_chip?(text) = Article::Title::TYPE_MARKERS.include?(text.downcase)

          def normalize(line) = StringUtil.squish_unicode(line)

          # Consecutive line runs (longest first, at most MAX_RUN_LINES) that read as one date.
          def date_runs(lines)
            lines = Array(lines)
            runs = []
            index = 0
            while index < lines.length
              run = MAX_RUN_LINES.downto(1).lazy.map { |size| lines[index, size] }
                                 .find { |candidate| date_shaped?(candidate.join(' ')) }
              runs << run if run
              index += run ? run.length : 1
            end
            runs
          end

          def parse_attr(value, time_zone:)
            parse_datetime(value.to_s.strip, time_zone:)
          end

          def parse_line(line, time_zone:)
            return unless date_shaped?(line)

            parse_datetime(date_core(line), time_zone:)
          end
        end
      end
    end
  end
end
