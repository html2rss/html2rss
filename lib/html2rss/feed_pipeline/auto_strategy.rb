# frozen_string_literal: true

require 'json'

module Html2rss
  class FeedPipeline
    # Retries feed extraction across concrete request strategies for the :auto plan.
    #
    # Owned by {FeedPipeline}; invoked only after {StrategyPlan} resolves +:auto+.
    # Hosted by the pipeline instance: session + extract call back into FeedPipeline.
    class AutoStrategy # rubocop:disable Metrics/ClassLength -- hop logic + logging stay co-located
      # Ordered list of concrete request strategies attempted by the :auto plan.
      CHAIN = %i[default botasaurus].freeze

      # Error classes that should abort the auto chain immediately.
      NON_RETRYABLE_ERRORS = [
        RequestService::UnknownStrategy,
        RequestService::UnsupportedUrlScheme,
        RequestService::RequestBudgetExceeded,
        RequestService::PrivateNetworkDenied,
        RequestService::CrossOriginFollowUpDenied,
        RequestService::ResponseTooLarge,
        RequestService::RedirectLimitReached,
        RequestService::DeterministicHttpStatus
      ].freeze

      # Transport failures preserved across a later hop that extracts zero items.
      # Re-raised from finalize_failure so web maps them to uncacheable gateway/blocked
      # decisions instead of EXTRACTION_EMPTY.
      TERMINAL_TRANSPORT_ERRORS = [
        RequestService::RequestTimedOut,
        RequestService::BlockedSurfaceDetected,
        RequestService::ConnectionFailed
      ].freeze

      # Remembers plain entry-fetch timeouts, so later runs for the URL skip to the next hop while Botasaurus can run.
      TIMEOUT_MEMO = TimeoutMemo.new

      # One strategy attempt: the strategy, its successor, its session and the chain's run state.
      Hop = Data.define(:strategy, :next_strategy, :request_session, :state)

      ##
      # @param strategies [Array<Symbol>] ordered concrete strategies to try
      # @param budget [RequestService::Budget] shared request budget across retries
      # @param pipeline [Html2rss::FeedPipeline] host for session + article extraction
      # @param config [Html2rss::Config] validated feed config
      # @param resources [Html2rss::FeedPipeline::RuntimePolicy::Resources] budget + policy
      # @return [void]
      def initialize(strategies:, budget:, pipeline:, config:, resources:)
        @strategies = strategies
        @budget = budget
        @pipeline = pipeline
        @config = config
        @resources = resources
        @scrape_target = ScrapeTarget.from_config(config)
      end

      ##
      # @return [Html2rss::FeedPipeline::PipelineOutcome] scrape-finished state for materialization
      def call
        state = run_attempts
        return state.result if state.succeeded?

        state.raise_failure!
      end

      private

      attr_reader :strategies, :budget, :pipeline, :config, :resources, :scrape_target

      def run_attempts
        AttemptState.new.tap do |state|
          strategies.each_with_index do |strategy, index|
            hop = { strategy:, next_strategy: strategies[index + 1], state: }
            recent_timeout?(**hop) ? skip_recent_timeout(**hop) : attempt(**hop)
            break if state.succeeded? || state.aborted?
          end
          forget_skip_without_fallback(state)
        end
      end

      # The plain hop is skipped only when a later hop exists and Botasaurus can run, so the last hop always runs.
      def recent_timeout?(strategy:, next_strategy:, **)
        strategy == :default && next_strategy && RequestService.botasaurus_configured? &&
          TIMEOUT_MEMO.recent?(**memo_target)
      end

      # A fresh timeout stands in for the skipped fetch, so the run fails and reports as the timed-out one did.
      def skip_recent_timeout(strategy:, next_strategy:, state:)
        message = "#{strategy} fetch timed out within the last #{TimeoutMemo::TTL_SECONDS}s; skipped"
        error = RequestService::RequestTimedOut.new(message)
        state.record_skip(strategy:, error:, reason: :recent_timeout)
        log_skip(strategy:, next_strategy:, error:)
      end

      # Skipping pays off only while the fallback answers; with the scraper unavailable the next run tries plain again.
      def forget_skip_without_fallback(state)
        return unless state.skipped? && %i[scraper_unavailable environment].include?(state.last_error&.kind)

        TIMEOUT_MEMO.forget(**memo_target)
      end

      def memo_target = { url: scrape_target.effective_url, policy: resources.policy }

      # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize -- hop timing + NON_RETRYABLE rescue stay co-located
      def attempt(strategy:, next_strategy:, state:)
        started_ms = monotonic_ms
        request_session = pipeline.request_session_for(
          config, strategy:, resources:, scrape_url: scrape_target.effective_url
        )
        response = fetch_entry(request_session, strategy)
        RequestService.check_entry_status!(response)
        # Everything after the entry fetch leaves the next strategy its initial request slot.
        hop = Hop.new(strategy:, next_strategy:, request_session:, state:)
        budget.holding(next_strategy ? 1 : 0) { process_response(hop, response, monotonic_ms - started_ms) }
      rescue *NON_RETRYABLE_ERRORS => error
        state.record_error(strategy:, error:, elapsed_ms: monotonic_ms - started_ms)
        state.abort!
      rescue Html2rss::Error => error
        state.record_error(strategy:, error:, elapsed_ms: monotonic_ms - started_ms)
        log_hop_error(strategy:, next_strategy:, error:, request_session:) if next_strategy && request_session
      end

      # Only a plain entry fetch that had its full time ceiling is remembered: a budget-shortened timeout says
      # nothing about the site, and follow-up timeouts never reach here.
      def fetch_entry(request_session, strategy)
        full_ceiling = budget.remaining_timeout_seconds >= resources.policy.attempt_timeout_seconds
        request_session.fetch_initial_response
      rescue RequestService::RequestTimedOut
        TIMEOUT_MEMO.record(**memo_target) if strategy == :default && full_ceiling
        raise
      end

      # rubocop:disable-next Metrics/AbcSize, Metrics/MethodLength -- extract + resolution delegate
      def process_response(hop, response, elapsed_ms)
        fetched = response
        response, extraction = pipeline.extract_following_refresh(
          config:, response:, request_session: hop.request_session, policy: resources.policy
        )
        target = scrape_target.followed(fetched, response)
        record_extraction(hop, response, extraction, elapsed_ms)
        Log.debug("#{self.class}: strategy=#{hop.strategy} items=#{extraction.articles.size} " \
                  "host=#{response.url.host} elapsed=#{format('%.3f', budget.elapsed_seconds)}s " \
                  "budget_remaining=#{budget_remaining_label}")

        return if resolve_entry(hop, response, extraction, target)
        return record_success(hop, response, extraction, scrape_target: target) if extraction.articles.any?

        log_info_hop_zero_items(hop, response) if hop.next_strategy
      end

      # The one record path for an extraction, whether it came from the entry fetch or the resolved retry.
      def record_extraction(hop, response, extraction, elapsed_ms = nil)
        hop.state.remember_response(response)
        hop.state.record_items(strategy: hop.strategy, items_count: extraction.articles.size,
                               transport_meta: response.transport_meta, elapsed_ms:)
      end

      # Runs the entry-resolution tournament once per chain and retries the winner's page.
      # The hold around the strategy's work keeps the later strategy's initial request slot from the tournament.
      #
      # @return [Boolean] true when the retry extraction yielded items and ended the chain
      # rubocop:disable-next Metrics/MethodLength -- eligibility, record, retry, error policy
      def resolve_entry(hop, response, extraction, target)
        return false if hop.state.resolution_tried?

        return false unless (resolution = run_tournament(hop, response, extraction, target))

        hop.state.remember_entry_resolution(resolution)
        resolution.applied && retry_succeeded?(hop, resolution)
      rescue RequestService::RequestBudgetExceeded
        log_resolution_failure('budget_exhausted', 'entry resolution skipped (request budget exhausted)')
        false
      rescue *NON_RETRYABLE_ERRORS
        raise
      rescue Html2rss::Error => error
        log_resolution_failure('retry_failed', "entry resolution retry failed (#{error.class})",
                               error_class: error.class.name)
        false
      end

      def run_tournament(hop, response, extraction, target)
        AutoSource::EntryResolution.call(
          response:, session: hop.request_session, config:, articles: extraction.articles,
          slots: budget.remaining_requests, entry_url: target.effective_url
        )
      end

      # Extracts the winner's already fetched response; the target turns sticky only when it yields items.
      def retry_succeeded?(hop, resolution)
        target = scrape_target.with_effective(resolution.scrape_url)
        extraction = extract_resolved(resolution:, strategy: hop.strategy, target:)
        record_extraction(hop, resolution.response, extraction)
        return false if extraction.articles.empty?

        record_success(hop, resolution.response, extraction, scrape_target: target)
        true
      end

      def extract_resolved(resolution:, strategy:, target:)
        retry_session = pipeline.request_session_for(config, strategy:, resources:, scrape_url: target.effective_url)
        retry_session.remember!(resolution.response.url)
        pipeline.extract(config:, response: resolution.response, request_session: retry_session)
      end

      # Logs an +entry_resolution.*+ warning. It lives here because this class runs the entry-resolution
      # retry and absorbs its failures; {AutoSource::EntryResolution} only owns the tournament and never logs them.
      #
      # @param event [String] suffix of the +entry_resolution.+ event name
      # @param summary [String] human-readable reason
      # @param error_class [String, nil] class name of the rescued error
      # @return [void]
      def log_resolution_failure(event, summary, error_class: nil)
        fields = { host: Url.from_absolute(config.url).host, error_class:, message: "EntryResolution: #{summary}" }
        Log.event(:warn, "entry_resolution.#{event}", **fields.compact)
      end

      def record_success(hop, response, extraction, scrape_target: self.scrape_target)
        strategy = hop.strategy
        attempt_count = hop.state.attempts.size
        hop.state.succeed!(response:, extraction:, selected_strategy: strategy, attempt_count:, scrape_target:)
        # Extra attempts under the first strategy are its entry-resolution retry, not a hop to the next strategy.
        log_selected(response:, strategy:, attempt_count:) unless strategy == strategies.first
      end

      def log_selected(response:, strategy:, attempt_count:)
        Log.event(
          :info, 'auto_fallback.selected',
          host: response.url.host,
          strategy: strategy.to_s,
          attempt_count:,
          message: "#{self.class}: auto selected strategy=#{strategy} after attempts=#{attempt_count} " \
                   "host=#{response.url.host} elapsed=#{format('%.3f', budget.elapsed_seconds)}s " \
                   "budget_remaining=#{budget_remaining_label}"
        )
      end

      def monotonic_ms = Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond)

      # rubocop:disable-next Metrics/AbcSize, Metrics/MethodLength -- shared payload then info/warn dispatch
      def log_hop_error(strategy:, next_strategy:, error:, request_session:)
        host = request_session.url.host
        detail = "host=#{host} elapsed=#{format('%.3f', budget.elapsed_seconds)}s " \
                 "budget_remaining=#{budget_remaining_label}"
        timed_out = error.is_a?(RequestService::RequestTimedOut)
        Log.event(
          timed_out ? :info : :warn, timed_out ? 'auto_fallback.timeout' : 'auto_fallback.error',
          host:,
          strategy: strategy.to_s,
          next_strategy: next_strategy.to_s,
          error_class: error.class.name,
          message: "#{self.class}: auto fallback #{strategy} -> #{next_strategy} " \
                   "after #{timed_out ? "timeout=#{error.class}" : "error=#{error.class}"} #{detail}"
        )
        Log.debug("#{self.class}: strategy=#{strategy} error=#{error.class}: #{error.message} #{detail}")
      end

      def log_skip(strategy:, next_strategy:, error:)
        host = Url.from_absolute(scrape_target.effective_url).host
        Log.event(
          :info, 'auto_fallback.skipped',
          host:, strategy: strategy.to_s, next_strategy: next_strategy.to_s, error_class: error.class.name,
          reason: 'recent_timeout',
          message: "#{self.class}: auto skipped #{strategy} -> #{next_strategy} after a recent timeout " \
                   "host=#{host} elapsed=#{format('%.3f', budget.elapsed_seconds)}s " \
                   "budget_remaining=#{budget_remaining_label}"
        )
      end

      def log_info_hop_zero_items(hop, response)
        host = response.url.host
        Log.event(
          :info, 'auto_fallback.zero_items',
          host:, strategy: hop.strategy, next_strategy: hop.next_strategy,
          message: "#{self.class}: auto fallback #{hop.strategy} -> #{hop.next_strategy} after zero extracted items " \
                   "host=#{host} elapsed=#{format('%.3f', budget.elapsed_seconds)}s " \
                   "budget_remaining=#{budget_remaining_label}"
        )
      end

      def budget_remaining_label
        format('%.3f', budget.remaining_timeout_seconds)
      end
    end
  end
end
