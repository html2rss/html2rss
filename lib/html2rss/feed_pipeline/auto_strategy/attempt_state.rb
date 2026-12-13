# frozen_string_literal: true

module Html2rss
  class FeedPipeline
    class AutoStrategy
      ##
      # Mutable run state for one auto-strategy chain: attempts plus selected result.
      class AttemptState
        attr_reader :attempts, :result, :last_response, :last_error, :entry_resolution,
                    :terminal_transport_error

        def initialize
          @attempts = []
          @result = nil
          @last_response = nil
          @last_error = nil
          @terminal_transport_error = nil
          @entry_resolution = nil
          @resolution_tried = false
          @aborted = false
        end

        # @return [Boolean] true when a strategy already yielded items
        def succeeded? = !result.nil?

        # @return [Boolean] whether attempts were aborted due to deterministic errors
        def aborted? = @aborted

        # @return [void]
        def abort!
          @aborted = true
        end

        # @return [Boolean] whether the chain skipped a hop (see {#record_skip})
        def skipped? = attempts.any? { |attempt| attempt.key?(:skipped) }

        # @return [Boolean] whether entry resolution already ran for this chain
        def resolution_tried? = @resolution_tried

        # Records the diagnostic and marks the tournament as run for this chain.
        #
        # @param result [Html2rss::AutoSource::EntryResolution::Result]
        # @return [void]
        def remember_entry_resolution(result)
          @resolution_tried = true
          @entry_resolution = AutoSource::EntryResolution::Diag.from_result(result)
        end

        # @param strategy [Symbol] strategy that raised
        # @param error [Html2rss::Error] caught error
        # @param elapsed_ms [Integer, nil] monotonic hop duration in milliseconds
        # @return [void]
        def record_error(strategy:, error:, elapsed_ms: nil)
          append_attempt(strategy:, error_class: error.class.name, error_kind: error.kind,
                         transport_meta: error.transport_meta, elapsed_ms:)
          @last_error = error
          return unless TERMINAL_TRANSPORT_ERRORS.any? { |klass| error.is_a?(klass) }

          @terminal_transport_error = error
        end

        # Records a hop the chain skipped; +error+ stands in for the outcome that made it skip.
        #
        # @param strategy [Symbol] skipped strategy
        # @param error [Html2rss::Error] stand-in failure, recorded like {#record_error}
        # @param reason [Symbol] why the hop was skipped (e.g. +:recent_timeout+)
        # @return [void]
        def record_skip(strategy:, error:, reason:)
          record_error(strategy:, error:)
          @attempts.last[:skipped] = reason
        end

        # @param strategy [Symbol] strategy that returned a response
        # @param items_count [Integer] extracted article count
        # @param transport_meta [Hash, nil] optional allowlisted upstream telemetry
        # @param elapsed_ms [Integer, nil] monotonic hop duration in milliseconds
        # @return [void]
        def record_items(strategy:, items_count:, transport_meta: nil, elapsed_ms: nil)
          @last_error = nil
          append_attempt(strategy:, items_count:, transport_meta:, elapsed_ms:)
        end

        # @param response [RequestService::Response] last response that reached extraction
        # @return [void]
        def remember_response(response)
          @last_response = response
        end

        # @param response [RequestService::Response] successful response
        # @param extraction [Html2rss::FeedPipeline::Extraction] its articles, drops and feed channel facts
        # @param selected_strategy [Symbol] concrete strategy that produced items
        # @param attempt_count [Integer] number of attempts recorded for this chain
        # @param scrape_target [Html2rss::FeedPipeline::ScrapeTarget]
        # @return [void]
        def succeed!(response:, extraction:, selected_strategy:, attempt_count:, scrape_target:)
          @result = PipelineOutcome.new(
            response:, selected_strategy:, attempt_count:, strategy_attempts: attempts,
            scrape_target:, entry_resolution:, **extraction.to_h
          )
        end

        # Raises the terminal transport error, last error, or NoItemsError with attempts attached.
        #
        # @return [void] always raises
        # @raise [Html2rss::Error, StandardError]
        def raise_failure!
          if (error = failure_error)
            error.attempts = attempts
            raise error
          end

          response = @last_response
          surface_category = AutoSource::Assessment.surface_category_for(response:) if response
          raise FeedPipeline.empty_feed_error(attempts:, surface_category:, response:)
        end

        private

        # +error_class+ is telemetry for people; consumers branch on the {ErrorKind} name in +error_kind+.
        def append_attempt(strategy:, transport_meta:, elapsed_ms:, items_count: nil, error_class: nil, error_kind: nil) # rubocop:disable Metrics/ParameterLists
          attempt = { strategy:, items_count:, error_class: }
          attempt[:error_kind] = error_kind unless error_kind.nil?
          attempt[:elapsed_ms] = elapsed_ms unless elapsed_ms.nil?
          attempt[:transport_meta] = transport_meta if transport_meta&.any?
          @attempts << attempt
        end

        def failure_error
          return @terminal_transport_error if @terminal_transport_error
          return if @last_error.nil? || @last_error.is_a?(RequestService::BotasaurusNotConfigured)

          @last_error
        end
      end
    end
  end
end
