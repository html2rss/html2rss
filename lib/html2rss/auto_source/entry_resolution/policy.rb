# frozen_string_literal: true

module Html2rss
  class AutoSource
    module EntryResolution
      ##
      # Decides whether, and how widely, an entry URL tournament should run after an extract.
      module Policy
        # Below this many admitted articles the entry page is searched for a better page (feed and listings).
        # Evidence, 47 saved real sites: every gain came from a page with 1 to 3 items; one site had 4 to 9
        # items and did not gain, so the floor between 4 and 10 is interpolated.
        ARTICLE_FLOOR = 10

        # Probe the feed slot and the listing candidates.
        FULL = :full
        # Probe the feed slot only, at most one request.
        FEED = :feed

        class << self
          ##
          # What the tournament may probe.
          #
          # A page at or above the floor still gets the feed slot when none of its items came from the site's
          # feed: a feed found only at a guessed path (not advertised) is the site's current stream, which a
          # full page of older or curated items does not show, and equal item counts at the 50-item cap hide that.
          # Pages that already carry feed items need no search.
          #
          # @param config [Html2rss::Config]
          # @param articles [Array<Html2rss::Article>] typed extract results (count derived)
          # @param response [Html2rss::RequestService::Response] the entry page, assessed only when the answer
          #   still depends on its surface
          # @return [Symbol, nil] {FULL}, {FEED}, or nil for no tournament
          def plan(config:, articles:, response:)
            raise InvalidError, 'articles must be an Array' unless articles.is_a?(Array)
            return unless eligible_config?(config)

            scope = scope_for(articles)
            return unless scope
            return if AutoSource::SurfaceCategory[AutoSource::Assessment.surface_category_for(response:)].blocked?

            scope
          end

          private

          def scope_for(articles)
            return FULL if articles.size < ARTICLE_FLOOR

            FEED unless articles.any? { |article| article.scraper == AutoSource::Scraper::NativeFeed }
          end

          def eligible_config?(config)
            return false unless config.auto_source
            return false if config.selectors

            Options.from_auto_source(config.auto_source).enabled?
          end
        end
      end
    end
  end
end
