# frozen_string_literal: true

require 'httpx'
require 'httpx/plugins/follow_redirects'
require 'httpx/plugins/callbacks'
require 'httpx/plugins/ssrf_filter'
require 'httpx/plugins/brotli'
require 'httpx/plugins/retries'

module Html2rss
  class RequestService
    ##
    # Strategy to use HTTPX for HTTP requests.
    # Provides native HTTP/2 with ALPN, built-in SSRF protection, streaming byte limits,
    # and redirect handling without monkey-patching.
    # rubocop:disable-next Metrics/ClassLength -- terminal redirect retry colocated with HTTPX transport
    class HttpxStrategy < Strategy
      # HTTPX default; kept explicit so ping reconnects cannot omit a bound.
      MAX_RETRIES = 3
      # Forces the selector timer retry path. Unset retry_after recurses in fetch_response;
      # combined with ping! on a reused closed selector that never decrements retries,
      # that overflows the stack and kills Falcon workers.
      RETRY_AFTER_SECONDS = 0.25
      # Base-session retries plugin defaults (stack-overflow guard for ping reconnects).
      # Per-request +session.with+ sets +max_retries: 0+; Ruby owns TimeoutError retries
      # against the monotonic deadline so HTTPX cannot stack read timeouts past the cap.
      # Do not reload +:fiber_concurrency+: a reused closed selector made +ping!+
      # skip decrementing retries and recurse until +SystemStackError+.
      #
      # @return [Hash{Symbol => Integer, Float}]
      RETRY_OPTIONS = { max_retries: MAX_RETRIES, retry_after: RETRY_AFTER_SECONDS }.freeze

      class << self
        # rubocop:disable ThreadSafety/ClassInstanceVariable
        # @return [HTTPX::Session]
        def base_session
          @base_session ||= HTTPX
                            .plugin(RedirectHeaderFilter)
                            .plugin(AltSvcOptOut)
                            .plugin(:callbacks)
                            .plugin(:brotli)
                            .plugin(:retries, **RETRY_OPTIONS)
        end

        # @return [HTTPX::Session]
        def base_ssrf_session
          @base_ssrf_session ||= base_session.plugin(NetworkGuardFilter)
        end

        # @return [HTTPX::Session] the opt-in session: only cloud metadata addresses are refused at connect time
        def base_metadata_session
          @base_metadata_session ||= base_session.plugin(MetadataGuardFilter)
        end
        # rubocop:enable ThreadSafety/ClassInstanceVariable
      end

      # Waits before a transient retry; specs inject a fake that advances a fake clock instead.
      SLEEPER = ->(seconds) { sleep(seconds) }

      ##
      # @param ctx [Context] the context for the request
      # @param sleeper [#call] called with the seconds to wait before each transient retry
      def initialize(ctx, sleeper: SLEEPER)
        super(ctx)
        @sleeper = sleeper
      end

      # Executes the request with runtime policy enforcement, returning the normalized response.
      #
      # @return [Response] normalized response
      def perform_execute
        deadline = request_deadline
        charge_budget!
        raw_response = request_with_deadline_retries(deadline:)
        build_response(raw_response)
      end

      private

      # Caps one strategy execute (Ruby retries included) so a hanging :default tier
      # cannot consume the full shared auto-fallback budget.
      #
      # @return [Float] monotonic deadline
      def request_deadline
        budget_timeout = ctx.budget.effective_timeout_seconds
        Process.clock_gettime(Process::CLOCK_MONOTONIC) + [budget_timeout, ctx.policy.attempt_timeout_seconds].min
      end

      def reset_redirect_tracking!
        @last_redirect_to = nil
        @terminal_redirect_retried = false
        @request_url_override = nil
        @current_url = request_url
        @header_scope = RedirectHeaderFilter::Scope.new(ctx.credential_origin)
      end

      # {TransientRetry} repeats timeouts and transient failures inside the one deadline; each attempt starts
      # from the requested URL. The caller has already charged the request's one budget slot; every attempt
      # only validates.
      def request_with_deadline_retries(deadline:)
        remaining = -> { deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC) }
        TransientRetry.new(remaining:, sleeper: @sleeper).call do
          reset_redirect_tracking!
          request_with_terminal_redirect_retry(deadline:)
        end
      end

      def request_with_terminal_redirect_retry(deadline:)
        raw_response = execute_http_request(deadline:)
        return raw_response unless redirect_limit_reached?(raw_response)

        unless terminal_redirect_retryable?(raw_response)
          raise RedirectLimitReached, "Too many redirects (status #{raw_response.status})"
        end

        retry_from_terminal_redirect!(raw_response, deadline:)
      end

      def redirect_limit_reached?(response)
        return false unless response.is_a?(HTTPX::Response)
        return false if response.status == 304
        return false unless (300..399).cover?(response.status)

        location = response.headers['location']
        !location.to_s.strip.empty?
      end

      # The Fetch standard resolves +Location+ against the URL of the response that sent it.
      def terminal_redirect_url(raw_response)
        location = raw_response.headers['location']
        if location && !location.empty?
          base = raw_response.uri || request_url
          return Html2rss::Url.from_relative(location, base)
        end

        @last_redirect_to
      rescue Html2rss::InvalidUrl => error
        raise MalformedResponse, error.message
      end

      def terminal_redirect_retryable?(raw_response)
        return false if @terminal_redirect_retried

        target = terminal_redirect_url(raw_response)
        target&.web? && target.to_s != request_url.to_s
      end

      def retry_from_terminal_redirect!(raw_response, deadline:)
        terminal_url = terminal_redirect_url(raw_response)
        @terminal_redirect_retried = true
        Log.debug("#{self.class}: redirect limit reached; retrying once from #{terminal_url}")
        begin_terminal_url_request!(terminal_url)
        new_response = execute_http_request(deadline:)
        if redirect_limit_reached?(new_response)
          raise RedirectLimitReached, "Too many redirects (status #{new_response.status})"
        end

        new_response
      end

      def begin_terminal_url_request!(terminal_url)
        validate_redirect!(terminal_url)
        @request_url_override = terminal_url
        @last_redirect_to = nil
        @current_url = terminal_url
      end

      def request_url
        @request_url_override || ctx.url
      end

      def execute_http_request(deadline:)
        validate_request!
        session = session_client(deadline)
        response = http_get(session)
        raise response.error if response.is_a?(HTTPX::ErrorResponse)

        response
      end

      # GET only. Overflow here is HTTPX retry recursion; the same error from
      # redirect handling or body decode must stay loud.
      def http_get(session)
        session.get(request_url.to_s, headers: @header_scope.headers_for(request_url, ctx.headers))
      rescue SystemStackError
        raise HTTPX::ConnectionError, 'HTTPX retry recursion exhausted'
      end

      def session_client(deadline)
        session = ctx.policy.allow_private_networks? ? self.class.base_metadata_session : self.class.base_ssrf_session
        session.with(session_options(deadline))
               .on_response_started { |_request, response| refuse_oversize!(response) }
               .on_response_body_chunk { |_request, response, _chunk| refuse_overflow!(response.body.bytesize) }
      end

      # A body that announces more than the transport ceiling is refused from its headers. The transport
      # ceiling is the feed allowance, so an HTML page that announces more than its own cap is refused
      # too. A chunked body announces nothing and is caught by {#refuse_overflow!} and {Strategy#guard_body!}.
      def refuse_oversize!(response)
        announced = response.headers['content-length'].to_i
        refuse_overflow!(announced)
        limit = ctx.policy.max_decompressed_bytes
        return unless announced > limit && response.content_type.mime_type == 'text/html'

        raise ResponseTooLarge, "Response exceeded #{limit} bytes"
      end

      # Core owns the transport byte ceiling (HTTPX reports its own only as an untyped +HTTPX::Error+):
      # the body is refused as soon as the received bytes pass {Policy#max_stream_bytes}.
      def refuse_overflow!(received)
        limit = ctx.policy.max_stream_bytes
        raise ResponseTooLarge, "Response exceeded #{limit} bytes" if received > limit
      end

      # Plugin retries stay off per request; Ruby owns deadline-bounded TimeoutError retries.
      def session_options(deadline)
        remaining = remaining_timeout_seconds(deadline)
        {
          timeout: session_timeouts(remaining),
          # HTTPX inflates each received chunk unbounded (106 brotli bytes can hold 64 MiB);
          # {CompressedBody} inflates the whole body under {Policy#max_inflate_bytes} instead.
          decompress_response_body: false,
          resolver_class: :system,
          **redirect_options,
          **RETRY_OPTIONS.merge(max_retries: 0)
        }
      end

      # Caller headers keep to the chain's origin until it leaves ({RedirectHeaderFilter::Scope}).
      def redirect_options
        scope = @header_scope
        { max_redirects: ctx.policy.max_redirects, follow_insecure_redirects: false, redirect_on: redirect_callback,
          redirect_headers: ->(url, headers) { scope.headers_for(url, headers) } }
      end

      def session_timeouts(remaining)
        {
          connect_timeout: [ctx.policy.connect_timeout_seconds, remaining].min,
          read_timeout: [ctx.policy.read_timeout_seconds, remaining].min,
          operation_timeout: remaining,
          request_timeout: remaining,
          total_request_timeout: remaining
        }
      end

      def redirect_callback
        lambda do |redirect_uri|
          to_url = normalize_url(redirect_uri)
          @last_redirect_to = to_url
          validate_redirect!(to_url)
          @current_url = to_url
          true
        end
      end

      def validate_redirect!(to_url)
        ctx.policy.validate_redirect!(from_url: @current_url, to_url:, origin_url: ctx.origin_url,
                                      relation: ctx.relation, advertisement: ctx.advertisement)
      end

      def build_response(response)
        headers = response.headers.to_h
        Response.new(
          body: CompressedBody.decode(response.body.to_s, headers:, limit: ctx.policy.max_inflate_bytes),
          headers:,
          url: response_url(response),
          status: response.status
        )
      end

      def response_url(response)
        return ctx.url unless (uri = response.uri)

        Html2rss::Url.from_absolute(uri.to_s)
      end

      def normalize_url(url)
        Html2rss::Url.from_absolute(url.to_s)
      end

      def remaining_timeout_seconds(deadline)
        remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        raise RequestTimedOut, 'Request timed out' if remaining <= 0

        remaining
      end

      def ssrf_error?(error)
        error.is_a?(HTTPX::ServerSideRequestForgeryError) || super
      end
    end
  end
end
