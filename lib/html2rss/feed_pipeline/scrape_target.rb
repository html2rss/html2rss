# frozen_string_literal: true

module Html2rss
  class FeedPipeline
    ScrapeTarget = Data.define(:entry_url, :effective_url)

    ##
    # Immutable entry vs effective scrape URLs for one pipeline run.
    #
    # Replaces mutating +Config#scrape_url=+ after {AutoSource::EntryResolution} rewrites the fetch URL.
    class ScrapeTarget
      ##
      # @param config [Html2rss::Config]
      # @return [ScrapeTarget]
      def self.from_config(config)
        entry = config.url
        new(entry_url: entry, effective_url: entry)
      end

      ##
      # @param fetched [RequestService::Response] the page fetched first
      # @param response [RequestService::Response] the page the articles came from (after a followed meta refresh)
      # @return [ScrapeTarget] this target, or the one at +response+ when a refresh moved the page
      def followed(fetched, response) = response.equal?(fetched) ? self : with_effective(response.url)

      ##
      # @param url [String, Html2rss::Url]
      # @return [ScrapeTarget]
      def with_effective(url)
        self.class.new(entry_url:, effective_url: Url.from_absolute(url).to_s)
      end
    end
  end
end
