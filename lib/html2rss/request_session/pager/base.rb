# frozen_string_literal: true

module Html2rss
  class RequestSession
    module Pager
      ##
      # Abstract base class for pagination strategies.
      class Base
        include Enumerable

        # Default maximum number of pages to fetch if omitted.
        # @return [Integer]
        DEFAULT_MAX_PAGES = 5

        # @param session [RequestSession] request session used to execute follow-ups
        # @param initial_response [RequestService::Response] first page response
        # @param config [Hash, Integer] pagination configuration or max_pages integer; +best_effort: true+ makes a
        #   spent request budget end pagination without a warning (an implicit page default, not a caller's request)
        # @param logger [Logger] logger used for pagination stop warnings
        def initialize(session:, initial_response:, config: {}, logger: Html2rss::Log)
          @session = session
          @initial_response = initial_response
          @config = config.is_a?(Hash) ? config : { max_pages: config }
          @logger = logger
        end

        # @yield [RequestService::Response] each page response
        # @return [Enumerator] enumerator when no block is given
        def each
          return enum_for unless block_given?

          yield initial_response

          current_response = initial_response
          session.effective_page_budget(max_pages).pred.times do |index|
            next_url = next_page_url(current_response, page_number: index + 2)
            break unless follow_up_allowed?(next_url)

            current_response = fetch_follow_up_response_or_stop(next_url, current_response.url)
            break unless current_response

            yield current_response
          end
        end

        private

        attr_reader :session, :initial_response, :config, :logger

        # @return [Integer] configured maximum pages (always a positive Integer)
        def max_pages
          value = config[:max_pages]
          value.is_a?(Integer) && value.positive? ? value : DEFAULT_MAX_PAGES
        end

        # Builds the URL for a 1-based page number by stepping one query parameter.
        #
        # @param page_response [RequestService::Response] page the next URL derives from
        # @param page_number [Integer] 1-based target page number
        # @param param [String, Symbol] query parameter name
        # @param start [Integer] value on page 1
        # @param step [Integer] increment per page
        # @return [Html2rss::Url]
        def stepped_url(page_response, page_number:, param:, start:, step:)
          url = page_response.url
          url.with_query_values(url.query_values.merge(param => start + ((page_number - 1) * step)))
        end

        # @param next_url [Html2rss::Url, String, nil]
        # @return [Boolean]
        def follow_up_allowed?(next_url)
          !next_url.to_s.empty? && !session.visited?(next_url)
        end

        # @param next_url [Html2rss::Url, String]
        # @param origin_url [Html2rss::Url, String]
        # @return [RequestService::Response, nil]
        def fetch_follow_up_response_or_stop(next_url, origin_url)
          session.follow_up(url: next_url, relation: :pagination, origin_url:)
        rescue RequestService::RequestBudgetExceeded => error
          warn_budget_stop(next_url, error) unless config[:best_effort]
          nil
        end

        # @param next_url [Html2rss::Url, String]
        # @param error [RequestService::RequestBudgetExceeded]
        # @return [void]
        def warn_budget_stop(next_url, error)
          logger.warn(
            "#{self.class}: pagination stopped at #{next_url} - #{error.message}. " \
            "Retry with --max-requests #{session.max_requests + 1} or increase request.max_requests in the config."
          )
        end
      end
    end
  end
end
