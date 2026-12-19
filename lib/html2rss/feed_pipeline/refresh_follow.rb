# frozen_string_literal: true

module Html2rss
  class FeedPipeline
    ##
    # Follows +<meta http-equiv="refresh">+ from a page that yielded no articles: such a page is a redirect
    # stub, and the refresh names the page that holds the content. A page that yields articles is never
    # followed, and neither is a target that is not http(s) or that the chain already visited (a page
    # refreshing itself is scraped as it is). Each hop is a redirect: it is charged against the policy's
    # +max_redirects+ ({RequestService::Policy#enforce_redirect_limit!}), spends a request slot, and is a
    # fetch of the entry page ({RequestService.check_entry_status!}). The refresh value is parsed by
    # {Html::MetaRefresh}; the delay is not waited for.
    class RefreshFollow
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
      def call(response, extraction)
        seen = Set[response.url]
        hops = 0
        while extraction.articles.empty? && (target = target_for(response, seen))
          policy.enforce_redirect_limit!(hops += 1)
          response = fetch(target)
          seen << target << response.url
          extraction = yield response
        end
        [response, extraction]
      end

      private

      attr_reader :request_session, :policy

      def target_for(response, seen)
        return unless response.html_response?
        return unless (ref = Html::MetaRefresh.target_in(response.parsed_body))

        url = Url.resolve_web(ref, response.base_url)
        url unless url.nil? || seen.include?(url)
      end

      def fetch(target)
        request_session.follow_up(url: target, relation: :initial, origin_url: request_session.url)
                       .tap { RequestService.check_entry_status!(_1) }
      end
    end
  end
end
