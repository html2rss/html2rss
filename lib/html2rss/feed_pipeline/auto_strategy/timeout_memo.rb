# frozen_string_literal: true

module Html2rss
  class FeedPipeline
    class AutoStrategy
      ##
      # Process-local negative cache for the :auto chain: remembers that the plain (+default+) entry fetch of
      # a URL timed out, so later runs within {TTL_SECONDS} go straight to the next hop.
      #
      # Keyed per URL, never by host (see {#key_for}). Bounded to {MAX_ENTRIES}; the oldest entry goes first.
      # Thread-safe; expiry uses the monotonic clock.
      class TimeoutMemo
        # Seconds a recorded timeout keeps the plain hop skipped.
        TTL_SECONDS = 300
        # Most URLs remembered at once.
        MAX_ENTRIES = 1_000

        def initialize
          @expiries = {}
          @mutex = Mutex.new
        end

        ##
        # @param url [String] effective scrape URL
        # @param policy [RequestService::Policy] request policy of the run
        # @return [Boolean] true while a plain-fetch timeout for the URL is within {TTL_SECONDS}
        def recent?(url:, policy:)
          key = key_for(url, policy)
          @mutex.synchronize do
            purge_expired
            @expiries.key?(key)
          end
        end

        ##
        # @param url [String] effective scrape URL
        # @param policy [RequestService::Policy] request policy of the run
        # @return [void]
        def record(url:, policy:)
          key = key_for(url, policy)
          @mutex.synchronize do
            @expiries.delete(key)
            purge_expired
            @expiries.shift if @expiries.size >= MAX_ENTRIES
            @expiries[key] = now + TTL_SECONDS
          end
        end

        ##
        # @param url [String] effective scrape URL
        # @param policy [RequestService::Policy] request policy of the run
        # @return [void]
        def forget(url:, policy:)
          key = key_for(url, policy)
          @mutex.synchronize { @expiries.delete(key) }
        end

        ##
        # Forgets every recorded timeout.
        #
        # @return [void]
        def clear
          @mutex.synchronize { @expiries.clear }
        end

        private

        # A timeout is evidence only for a fetch of the same URL that shapes its response the same way
        # ({RequestService::Policy#cache_key}: redirects, size caps, private networks) and waits as long
        # ({RequestService::Policy#attempt_timeout_seconds}).
        def key_for(url, policy) = [url, policy.cache_key, policy.attempt_timeout_seconds]

        # Entries are kept in recording order and share one TTL, so expired ones lead the hash.
        def purge_expired
          @expiries.shift while (first = @expiries.first) && first.last <= now
        end

        def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end
  end
end
