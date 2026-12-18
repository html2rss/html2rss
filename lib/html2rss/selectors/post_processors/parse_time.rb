# frozen_string_literal: true

require 'date'
require 'time'
require 'tzinfo'

module Html2rss
  class Selectors
    module PostProcessors
      ##
      # Returns the {https://www.w3.org/Protocols/rfc822/ RFC822} representation of a time.
      #
      # Imagine this HTML structure:
      #
      #     <p>Published on <span>2019-07-02</span></p>
      #
      # YAML usage example:
      #
      #    selectors:
      #      description:
      #        selector: span
      #        post_process:
      #          name: 'parse_time'
      #          time_zone: 'Europe/Berlin'
      #
      # Would return:
      #    "Tue, 02 Jul 2019 00:00:00 +0200"
      #
      # Month names of de, fr, es, it, nl, pt, sv, da and pl are read as such; an unknown month word is no date.
      # A zoned string goes to `Time.parse`.
      class ParseTime < Base
        # Expected Ruby class for the extracted value before this post-processor runs.
        VALUE_TYPE = String

        # Config-facing options contract (none).
        OPTIONS = [].freeze

        # JSON Schema description, exported by {SchemaExport}.
        DESCRIPTION = 'Parse a time string (month names of 9 languages included) and return RFC822, ' \
                      'using the channel `time_zone`.'

        # Example post-process objects for JSON Schema +examples+.
        EXAMPLES = [
          { 'name' => 'parse_time' }
        ].freeze

        # @param identifier [String] IANA time zone name
        # @return [TZInfo::Timezone]
        def self.timezone(identifier)
          timezones[identifier] ||= TZInfo::Timezone.get(identifier)
        end

        # rubocop:disable-next ThreadSafety/ClassInstanceVariable
        def self.timezones
          @timezones ||= {}
        end
        private_class_method :timezones

        ##
        # Ensures +context.time_zone+ is a non-empty String before parsing.
        #
        # @param _value [String] extracted time string (unused; type-checked via VALUE_TYPE)
        # @param context [Selectors::StepEnv] must carry a usable +time_zone+
        # @return [void]
        # @raise [MissingOption] when time_zone is nil or empty
        def self.validate_args!(_value, context)
          time_zone_value = context.time_zone

          raise MissingOption, 'time_zone cannot be nil or empty', [], cause: nil if time_zone_value.nil?

          assert_type(time_zone_value, String, :time_zone, context:)
          raise MissingOption, 'time_zone cannot be nil or empty', [], cause: nil if time_zone_value.empty?
        end

        ##
        # Converts the provided time string to RFC822 format, taking into account the time_zone.
        #
        # Uses in-memory +TZInfo::Timezone+ conversion so parsing never mutates +ENV['TZ']+
        # (which would invalidate libc +tzset+ and re-read zoneinfo from disk).
        #
        # @return [String] RFC822 formatted time
        # @raise [TZInfo::InvalidTimezoneIdentifier] if the configured time zone is invalid
        def call
          parse_time(value, context.time_zone).rfc822
        end

        private

        def parse_time(string, time_zone)
          string = Article::PublishedAt::MonthNames.localize(string)
          components = Article::PublishedAt.components(string) || {} # an unknown month word reads as no date
          if components[:zone] || components.key?(:offset)
            Time.parse(string)
          else
            local_time_in_zone(components, time_zone)
          end
        end

        def local_time_in_zone(components, time_zone)
          self.class.timezone(time_zone).local_time(
            components[:year],
            components[:mon],
            components[:mday],
            components[:hour] || 0,
            components[:min] || 0,
            components[:sec] || 0
          )
        end
      end
    end
  end
end
