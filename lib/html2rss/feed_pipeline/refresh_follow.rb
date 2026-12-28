# frozen_string_literal: true

module Html2rss
  class FeedPipeline
    ##
    # Follows +<meta http-equiv="refresh">+ from a page that yielded no articles: such a page is a redirect
    # stub, and the refresh names the page that holds the content. A page that yields articles is never
    # followed, and neither is a target that is not http(s) or that the chain already visited (a page
    # refreshing itself is scraped as it is). URLs are compared and followed without their fragment, which
    # never reaches a server: a refresh to +#top+ is the same page, not a hop.
    # Each hop is a redirect: it is charged against the policy's
    # +max_redirects+ ({RequestService::Policy#enforce_redirect_limit!}) together with the HTTP redirects that
    # reached each page ({RequestService::Response#redirects}), so the whole chain shares one budget. It spends
    # a request slot, is checked like an HTTP redirect hop ({RequestService::Policy#validate_redirect!}, so
    # https never drops to http) and is a fetch of the entry page ({RequestService.check_entry_status!}). The
    # refresh value is parsed by {Html::MetaRefresh}; the delay is not waited for.
    #
    # A hop that fails (denied, blocked, out of request slots, unreachable) ends the chain on the page read so
    # far, so the strategy chain carries on as it would without the refresh; only the redirect limit raises.
    class RefreshFollow
      # Request slots a feed run plans for one followed refresh ({RuntimePolicy.baseline_request_budget_for}).
      REQUEST_SLOTS = 1

      ##
      # @param request_session [Html2rss::RequestSession] the session that fetched the first page
      # @param policy [RequestService::Policy] the run's request policy
      def initialize(request_session:, policy:)
        @request_session = request_session
        @policy = policy
      end

      ##
      # @param response [RequestService::Response] the first page
      # @param extraction [Extraction] what the first page yielded
      # @yieldparam response [RequestService::Response] a followed page
      # @yieldreturn [Extraction] what that page yields
      # @return [Array(RequestService::Response, Extraction)] the page the chain ended on and its extraction
      #   (the first page's when nothing was followed)
      # @raise [RequestService::RedirectLimitReached] when the chain is longer than +max_redirects+
      # rubocop:disable-next Metrics/AbcSize, Metrics/MethodLength -- one loop owns the chain's hop count
      def call(response, extraction)
        seen = Set.new([request_session.url, response.url], &:without_fragment)
        hops = response.redirects
        while extraction.articles.empty? && (target = target_for(response, seen))
          policy.enforce_redirect_limit!(hops += 1)
          break unless (followed = fetch(response, target))

          policy.enforce_redirect_limit!(hops += followed.redirects)
          seen << target << followed.url.without_fragment
          response = followed
          extraction = yield response
        end
        [response, extraction]
      end

      private

      attr_reader :request_session, :policy

      def target_for(response, seen)
        return unless response.html_response?
        return unless (ref = Html::MetaRefresh.target_in(response.parsed_body))

        url = Url.resolve_web(ref, response.base_url)&.without_fragment
        url unless url.nil? || seen.include?(url)
      end

      # @return [RequestService::Response, nil] the target page, nil when the hop failed
      def fetch(from, target)
        policy.validate_redirect!(from_url: from.url, to_url: target, origin_url: request_session.url,
                                  relation: :initial)
        request_session.follow_up(url: target, relation: :initial, origin_url: request_session.url)
                       .tap { RequestService.check_entry_status!(_1) }
      rescue RequestService::RedirectLimitReached
        raise
      rescue Html2rss::Error => error
        log_failure(target, error)
      end

      # @return [nil]
      def log_failure(target, error)
        message = "RefreshFollow: refresh to #{target.host} not followed (#{error.class})"
        Log.event(:warn, 'meta_refresh.failed', host: target.host, error_class: error.class.name, message:)
        nil
      end
    end
  end
end
