# frozen_string_literal: true

module Html2rss
  class AutoSource
    module EntryResolution
      ##
      # Decides whether, and how widely, an entry URL tournament should run after an extract.
      #
      # The rule only ever removes searches the earlier rule made; it never adds one. A search needs the
      # earlier trigger ({.legacy_trigger?}) and then narrows by item count.
      module Policy
        # Below this many admitted articles the search is a full one (feed slot and listings).
        # Evidence, 47 saved real sites: every gain came from a page with 1 to 3 items; one site had 4 to 9
        # items and did not gain, so the floor between 4 and 10 is interpolated.
        ARTICLE_FLOOR = 10
        # The earlier trigger's item floor: fewer articles than this always searched.
        LEGACY_FLOOR = 3

        # Probe the feed slot and the listing candidates.
        FULL = :full
        # Probe the feed slot only, at most one request.
        FEED = :feed

        class << self
          ##
          # What the tournament may probe.
          #
          # - {FULL}: the earlier trigger holds and there are fewer than {ARTICLE_FLOOR} articles.
          # - {FEED}: the earlier trigger holds, there are {ARTICLE_FLOOR} or more articles and none came from the
          #   site's feed. A feed at a guessed path (not advertised, so the first extract never read it) is the
          #   site's current stream, and equal item counts at the 50-item cap hide that; it replaces the page
          #   only with strictly more items than the page had before the cap.
          # - nil: anything else, and always a blocked surface or a config that is not eligible.
          #
          # @param config [Html2rss::Config]
          # @param articles [Array<Html2rss::Article>] typed extract results (count derived)
          # @param response [Html2rss::RequestService::Response] the entry page, assessed only when the counts
          #   leave the answer open
          # @return [Symbol, nil] {FULL}, {FEED}, or nil for no tournament
          def plan(config:, articles:, response:)
            raise InvalidError, 'articles must be an Array' unless articles.is_a?(Array)
            return unless eligible_config?(config)

            scope = scope_for(articles)
            return unless scope

            category = AutoSource::SurfaceCategory[AutoSource::Assessment.surface_category_for(response:)]
            scope if !category.blocked? && legacy_trigger?(articles, category)
          end

          private

          # The count-only part of the answer: it needs no assessment of the page.
          def scope_for(articles)
            return FULL if articles.size < ARTICLE_FLOOR

            FEED unless articles.any? { |article| article.scraper == AutoSource::Scraper::NativeFeed }
          end

          # The earlier trigger: few articles, a weak surface, or a NativeFeed majority.
          def legacy_trigger?(articles, category)
            articles.size < LEGACY_FLOOR || category.weak? || native_feed_majority?(articles)
          end

          def native_feed_majority?(articles)
            native = articles.count { |article| article.scraper == AutoSource::Scraper::NativeFeed }
            articles.any? && native * 2 >= articles.size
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
