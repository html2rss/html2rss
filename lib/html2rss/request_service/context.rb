# frozen_string_literal: true

module Html2rss
  class RequestService
    ##
    # Holds information needed to send requests to websites.
    # To be passed down to the RequestService's strategies.
    class Context
      # Raised when a context is built without its runtime policy or request budget.
      class InvalidError < Html2rss::ContractError; end

      # A caller request ID the Botasaurus scraper accepts once a +.+ and 8 hex digits are appended: at most 119
      # characters of +[A-Za-z0-9._-]+, no +..+, and no trailing +.+ (botasaurus-scrape-api +infra/request_id.py+).
      REQUEST_ID_FORMAT = /\A(?!.*\.\.)[A-Za-z0-9._-]{0,118}[A-Za-z0-9_-]\z/

      ##
      # Whether a caller request ID is kept: the rule callers use to pre-check an ID before passing +request_id:+.
      #
      # @param request_id [Object] the candidate request ID
      # @return [Boolean] true for an ASCII String matching {REQUEST_ID_FORMAT}
      def self.valid_request_id?(request_id)
        request_id.is_a?(String) && request_id.ascii_only? && REQUEST_ID_FORMAT.match?(request_id)
      end

      ##
      # @param url [String, Html2rss::Url] the URL to request
      # @param headers [Hash] HTTP request headers
      # @param request [Hash] request specific options passed to strategies
      # @param request_options [Hash] runtime request options
      # @option request_options [Symbol] :relation why this request is being made
      # @option request_options [String, Html2rss::Url, nil] :origin_url originating URL for same-origin checks
      # @option request_options [String, Html2rss::Url, nil] :credential_origin the session's configured request URL;
      #   caller headers keep to its origin for the whole session (defaults to +url+)
      # @option request_options [Policy] :policy runtime request policy
      # @option request_options [Budget] :budget shared request budget for the feed build
      # @option request_options [FeedAdvertisement, nil] :advertisement page proof for an +:advertised_feed+ follow-up
      # @option request_options [String, nil] :request_id the caller's correlation ID; one outside
      #   {REQUEST_ID_FORMAT} is dropped
      # @raise [InvalidError] if policy or budget is nil or budget is missing
      def initialize(url:, headers: {}, request: {}, **request_options)
        @url = Html2rss::Url.from_absolute(url)
        @headers = normalize_headers(headers).freeze
        @request = normalize_request(request).freeze
        assign_request_options(request_options)
      end

      # @return [Html2rss::Url] the parsed and normalized URL
      attr_reader :url

      # @return [Hash] the HTTP request headers
      attr_reader :headers

      # @return [Hash] the request specific options
      attr_reader :request

      # @return [Symbol] the request relation
      attr_reader :relation

      # @return [Html2rss::Url] the initial URL for the feed build
      attr_reader :origin_url

      # The session's configured request URL. Caller headers (Authorization, Cookie, config +headers+) keep to
      # its origin for the whole session ({RedirectHeaderFilter::Scope}); unlike {#origin_url}, follow-ups never
      # move it, even after the initial request redirected elsewhere.
      #
      # @return [Html2rss::Url]
      attr_reader :credential_origin

      # @return [Policy] the runtime request policy
      attr_reader :policy

      # @return [Budget] the shared request budget
      attr_reader :budget

      # @return [FeedAdvertisement, nil] the page's advertised feeds, for an +:advertised_feed+ follow-up
      attr_reader :advertisement

      # @return [String, nil] the caller's correlation ID, nil when none or an invalid one was given
      attr_reader :request_id

      ##
      # Whether caller headers and configured cookies may reach this request: only while it stays on the
      # {#credential_origin} (the rule {RedirectHeaderFilter} applies to HTTP redirect chains).
      #
      # @return [Boolean]
      def caller_credentials? = Policy.same_origin?(url, credential_origin)

      ##
      # Builds a follow-up request context sharing headers, credential origin, policy, request ID, and (unless
      # given) budget.
      #
      # @param url [String, Html2rss::Url] the follow-up URL
      # @param relation [Symbol] why the follow-up is being made
      # @param origin_url [String, Html2rss::Url] effective origin for same-origin checks
      # @param advertisement [FeedAdvertisement, nil] page proof for an +:advertised_feed+ follow-up
      # @param budget [Budget] request budget, the shared one unless a separate allowance is given
      # @return [Context] derived request context
      def follow_up(url:, relation:, origin_url: self.origin_url, advertisement: nil, budget: self.budget)
        self.class.new(url:, headers:, request:, relation:, origin_url:, credential_origin:, policy:, budget:,
                       advertisement:, request_id:)
      end

      private

      # rubocop:disable-next Metrics/AbcSize -- one assignment per request option
      def assign_request_options(request_options)
        @relation = request_options.fetch(:relation, :initial)
        @policy = request_options.fetch(:policy, Policy.default)
        raise InvalidError, 'policy must not be nil' if @policy.nil?

        @origin_url = normalized_origin_url(request_options[:origin_url])
        @credential_origin = Url.from_absolute(request_options[:credential_origin] || @url)
        @advertisement = request_options[:advertisement]
        @request_id = valid_request_id(request_options[:request_id])
        @budget = request_options.fetch(:budget) { raise InvalidError, 'budget is required' }
        raise InvalidError, 'budget must not be nil' if @budget.nil?
      end

      # +ascii_only?+ first: matching an invalid or ASCII-incompatible string would raise.
      def valid_request_id(request_id)
        -request_id if self.class.valid_request_id?(request_id)
      end

      def normalized_origin_url(origin_url)
        source = origin_url || @url
        Html2rss::Url.from_absolute(source)
      end

      def normalize_headers(headers)
        headers.to_h do |key, value|
          [key.to_s, value]
        end
      end

      def normalize_request(request)
        HashUtil.deep_symbolize_keys(request, context: 'request')
      end
    end
  end
end
