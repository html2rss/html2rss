# frozen_string_literal: true

module Html2rss
  class AutoSource
    module EntryResolution
      ##
      # Decides whether an entry URL tournament should run after a weak extract.
      module Policy
        # Minimum admitted articles before the entry URL is considered strong enough.
        # Replayed on 47 real sites: every gain came from a page with 1 to 3 items; pages with 10+ never gained.
        ARTICLE_FLOOR = 10

        class << self
          ##
          # @param config [Html2rss::Config]
          # @param articles [Array<Html2rss::Article>] typed extract results (count derived)
          # @param surface_category [Html2rss::AutoSource::SurfaceCategory, Symbol]
          # @return [Boolean]
          def resolve?(config:, articles:, surface_category:)
            raise InvalidError, 'articles must be an Array' unless articles.is_a?(Array)
            return false unless eligible_config?(config)

            category = SurfaceCategory[surface_category]
            return false if category.blocked?

            articles.size < ARTICLE_FLOOR
          end

          private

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
