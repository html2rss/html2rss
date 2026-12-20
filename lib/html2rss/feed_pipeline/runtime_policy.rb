# frozen_string_literal: true

module Html2rss
  class FeedPipeline
    ##
    # Planner for the runtime request policy and budgets of a feed run.
    #
    # HTTP request slots (pagination, document GETs, a followed meta refresh, next-strategy hops) are planned
    # from configuration options.
    class RuntimePolicy
      # Policy plus Budget from one config expansion (shared meters for a feed run).
      Resources = Data.define(:policy, :budget)

      ##
      # @param config [Html2rss::Config] validated feed config
      # @return [Html2rss::RequestService::Policy] request policy derived from runtime config
      def self.from_config(config)
        RequestService::Policy.new(
          max_requests: effective_max_requests_for(config),
          max_redirects: config.max_redirects,
          allow_private_networks: RequestService.private_networks_allowed?,
          total_timeout_seconds: config.total_timeout_seconds || RequestService::Policy::DEFAULTS[:total_timeout_seconds]
        )
      end

      ##
      # Builds policy and budget from one `from_config` so FeedPipeline does not dual-own expansion.
      #
      # @param config [Html2rss::Config] validated feed config
      # @return [Resources] shared policy + budget for the feed build
      def self.resources_for(config)
        policy = from_config(config)
        Resources.new(
          policy:,
          budget: RequestService::Budget.new(
            max_requests: policy.max_requests,
            total_timeout_seconds: policy.total_timeout_seconds
          )
        )
      end

      ##
      # Reserve enough HTTP request slots for the initial request plus predictable
      # follow-ups.
      #
      # @param config [Html2rss::Config] validated feed config
      # @return [Integer] number of reserved baseline request slots
      def self.baseline_request_budget_for(config)
        1 +
          RefreshFollow::REQUEST_SLOTS +
          pager_request_slots_for(config) +
          AutoSource.request_slots_for(config.auto_source) +
          AutoSource::EntryResolution.request_slots_for(config.auto_source) +
          StrategyPlan.resolve(config.strategy).request_slots
      end

      class << self
        private

        # Selector pagination and auto-source +max_pages+ (default {AutoSource::DEFAULT_MAX_PAGES}) both reserve
        # their follow-ups from {RequestSession::Pager}.
        def pager_request_slots_for(config)
          RequestSession::Pager.request_slots_for(config.selectors&.dig(:items, :pagination)) +
            RequestSession::Pager.request_slots_for(auto_source_max_pages(config.auto_source))
        end

        def auto_source_max_pages(auto_source)
          auto_source && (auto_source[:max_pages] || AutoSource::DEFAULT_MAX_PAGES)
        end

        def effective_max_requests_for(config)
          return config.max_requests if config.explicit_max_requests?

          [baseline_request_budget_for(config), config.max_requests].max
        end
      end
    end
  end
end
