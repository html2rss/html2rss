# frozen_string_literal: true

require 'time'

module Html2rss
  class RequestService
    ##
    # Repeats one plain-HTTP request while its outcome is transient and the wait fits the request deadline.
    #
    # A GET is idempotent, so a server-side failure (5xx except 501 and 505), a request timeout (408), a rate
    # limit (429), a reset connection or a truncated body may succeed on the next try. A refused connection, a
    # DNS failure or any other 4xx will not. The wait backs off 1s, 2s, 4s; a Retry-After header (RFC 9110
    # §10.2.3, delta-seconds or HTTP-date) can only lengthen it, and no wait exceeds {MAX_WAIT_SECONDS}. A retry
    # runs only when the wait plus {MIN_ATTEMPT_SECONDS} fits the remaining deadline; otherwise the last outcome
    # stands, so the caller's normal status and error handling applies.
    #
    # A transport timeout already spent its time, so it retries at once while any time is left. That includes
    # HTTPX connect and resolve timeouts (+HTTPX::TimeoutError+ subclasses), which were retried before transient
    # retries existed and stay out of this class's scope. All outcomes share {MAX_RETRIES}.
    class TransientRetry
      # Retries after the first attempt, timeouts included.
      MAX_RETRIES = 3
      # First backoff; each further retry doubles it.
      BASE_WAIT_SECONDS = 1.0
      # Ceiling on any one wait, whatever Retry-After asks for.
      MAX_WAIT_SECONDS = 60.0
      # Time a retried attempt needs at least, so a retry never starts with a doomed sliver of the deadline.
      MIN_ATTEMPT_SECONDS = 2.0
      # Statuses a repeated GET may turn into a success; 501 and 505 refuse the request itself.
      STATUSES = (Set[408, 429, *500..599] - [501, 505]).freeze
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
        [backoff, retry_after_seconds(retry_after, now)].compact.max.clamp(..MAX_WAIT_SECONDS)
      end

      # Nil when absent or malformed; a negative or past value loses to the backoff in {.wait_seconds}.
      def self.retry_after_seconds(value, now)
        Integer(value, 10, exception: false)&.to_f || (Time.httpdate(value.to_s) - now)
      rescue ArgumentError
        nil
      end
      private_class_method :retry_after_seconds

      ##
      # @param remaining [#call] returns the seconds left on the request deadline (zero or negative when spent)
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
      def call(&)
        (0..).each do |retry_number|
          outcome = attempt(&)
          next if retry_number < MAX_RETRIES && retryable?(outcome) && waited?(outcome, retry_number)

          return settle(outcome)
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

      # @return [Boolean] whether it waited for a retry that fits the deadline
      def waited?(outcome, retry_number)
        remaining = @remaining.call
        return remaining.positive? if outcome.is_a?(HTTPX::TimeoutError)

        retry_after = outcome.headers['retry-after'] unless outcome.is_a?(Exception)
        wait = self.class.wait_seconds(retry_number, retry_after)
        return false unless wait + MIN_ATTEMPT_SECONDS < remaining

        @sleeper.call(wait)
        true
      end
    end
  end
end
