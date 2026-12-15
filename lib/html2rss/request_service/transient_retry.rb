# frozen_string_literal: true

require 'time'

module Html2rss
  class RequestService
    ##
    # Repeats one plain-HTTP request while its outcome is transient and the wait fits the request deadline.
    #
    # A GET is idempotent, so a server-side failure (5xx), a request timeout (408), a rate limit (429), a reset
    # connection or a truncated body may succeed on the next try. A refused connection, a DNS failure or any
    # other 4xx will not. The wait backs off 1s, 2s, 4s; a Retry-After header (RFC 9110 §10.2.3, delta-seconds
    # or HTTP-date) can only lengthen it, and no wait exceeds {MAX_WAIT_SECONDS}. A transport timeout already
    # spent its time, so it retries at once. All of them share {MAX_RETRIES}, and a wait that does not fit the
    # caller's remaining deadline raises {RetryDeadlineExceeded} instead of sleeping.
    class TransientRetry
      # Retries after the first attempt, timeouts included.
      MAX_RETRIES = 3
      # First backoff; each further retry doubles it.
      BASE_WAIT_SECONDS = 1.0
      # Ceiling on any one wait, whatever Retry-After asks for.
      MAX_WAIT_SECONDS = 60.0
      # Statuses a repeated GET may turn into a success.
      STATUSES = Set[408, 429, *500..599].freeze
      # Mid-response transport failures: a reset connection, or a body that ended early.
      ERRORS = [Errno::ECONNRESET, EOFError].freeze

      ##
      # @param status [Integer] HTTP status of a response
      # @return [Boolean] whether repeating the request may succeed
      def self.status?(status) = STATUSES.include?(status)

      ##
      # @param retry_number [Integer] retries already made (0 before the first retry)
      # @param retry_after [String, nil] raw Retry-After header value
      # @param now [Time] wall-clock time an HTTP-date is measured from
      # @return [Float] seconds to wait: max(backoff, Retry-After), at most {MAX_WAIT_SECONDS}
      def self.wait_seconds(retry_number, retry_after, now: Time.now)
        backoff = BASE_WAIT_SECONDS * (2**retry_number)
        [backoff, retry_after_seconds(retry_after, now)].max.clamp(..MAX_WAIT_SECONDS)
      end

      # Malformed or negative values count as absent (0), so the backoff decides.
      def self.retry_after_seconds(value, now)
        seconds = Integer(value.to_s, 10, exception: false)
        return [seconds, 0].max.to_f if seconds

        [Time.httpdate(value.to_s) - now, 0.0].max
      rescue ArgumentError
        0.0
      end
      private_class_method :retry_after_seconds


      ##
      # @param remaining [#call] returns the seconds left on the request deadline; raises {RequestTimedOut} at zero
      # @param sleeper [#call] called with the seconds to wait before a retry
      def initialize(remaining:, sleeper:)
        @remaining = remaining
        @sleeper = sleeper
      end

      ##
      # Runs the block, then again after each transient outcome, until it succeeds, fails for good or runs out
      # of retries; the last outcome is returned or raised.
      #
      # @yieldreturn [HTTPX::Response] one attempt's response
      # @return [HTTPX::Response] the final response, possibly still a transient status
      # @raise [RetryDeadlineExceeded] when the next wait does not fit the remaining deadline
      def call(&)
        (0..).each do |retry_number|
          outcome = attempt(&)
          return settle(outcome) if retry_number == MAX_RETRIES || !retryable?(outcome)

          wait!(outcome, retry_number)
        end
      end

      private

      # The rescued errors are exactly the retryable ones, so any exception outcome is retryable.
      def attempt
        yield
      rescue HTTPX::TimeoutError, *ERRORS => error
        error
      end

      def settle(outcome)
        raise outcome if outcome.is_a?(Exception)

        outcome
      end

      def retryable?(outcome) = outcome.is_a?(Exception) || self.class.status?(outcome.status)

      def wait!(outcome, retry_number)
        return @remaining.call if outcome.is_a?(HTTPX::TimeoutError)

        status = outcome.status unless outcome.is_a?(Exception)
        wait = self.class.wait_seconds(retry_number, status && outcome.headers['retry-after'])
        remaining = @remaining.call
        refuse!(status ? "HTTP #{status}" : outcome.class.name, wait:, remaining:, status:) if wait >= remaining
        @sleeper.call(wait)
      end

      def refuse!(failure, wait:, remaining:, status:)
        raise RetryDeadlineExceeded.new(
          "#{failure} needs a #{wait}s wait before retrying; #{remaining.round(3)}s of the request deadline left",
          wait_seconds: wait, status:
        )
      end
    end
  end
end
