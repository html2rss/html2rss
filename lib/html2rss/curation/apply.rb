# frozen_string_literal: true

module Html2rss
  module Curation
    ##
    # The apply verb: builds the feed from a config once and owns its result.
    #
    # CLI, MCP and Ruby callers render the same {Result}; +save+ keeps a shipped feed in the {Registry::LocalBundle}.
    # The ship gate is {Result#empty?}: surfaces that
    # ship (CLI, MCP) refuse a feed with zero items, while {Html2rss.apply} returns the empty result
    # without raising.
    module Apply
      ##
      # One apply run: the built feed, its RSS document, and the ship-quality report.
      class Result
        # @return [Html2rss::FeedResult]
        attr_reader :feed_result

        # @return [Registry::LocalBundle::Entry, nil] the saved feed, when {Apply.call} ran with +save+ on a feed
        attr_reader :saved

        ##
        # @param raw_config [Hash{Symbol => Object}] feed configuration the feed was built from
        # @param pipeline_outcome [Html2rss::FeedPipeline::PipelineOutcome]
        # @param feed_result [Html2rss::FeedResult]
        def initialize(raw_config:, pipeline_outcome:, feed_result:)
          @raw_config = raw_config
          @pipeline_outcome = pipeline_outcome
          @feed_result = feed_result
        end

        ##
        # Saves the config this result was built from to +inventory+ (callers gate on {#empty?}).
        #
        # @param inventory [Registry::LocalBundle]
        # @param id [String, nil]
        # @param force [Boolean]
        # @return [self]
        def save_to(inventory, id: nil, force: false)
          @saved = inventory.save(@raw_config, id:, force:, title: to_rss.channel.title)
          @saved_directory = inventory.directory
          self
        end

        # @return [String, nil] the bundle directory the feed was saved to
        attr_reader :saved_directory

        ##
        # The ship gate: true when the rendered RSS has no items. Extracted articles with nothing to show are
        # left out of the RSS, so this checks {#item_count}, not the raw article list.
        #
        # @return [Boolean]
        def empty? = item_count.zero?

        ##
        # @return [RSS::Rss] the RSS document (built once)
        def to_rss = (@to_rss ||= feed_result.to_rss)

        ##
        # @param feed_url [String, nil] optional self URL for JSON Feed
        # @return [Hash] JSON Feed 1.1 hash
        def to_json_feed(feed_url: nil) = feed_result.to_json_feed(feed_url:)

        ##
        # @return [Html2rss::Status]
        def status = feed_result.status

        ##
        # @return [Integer] number of items in the rendered RSS document
        def item_count = to_rss.items.size

        ##
        # @return [Html2rss::Curation::Test::QualityReport] ship-quality audit of the rendered RSS items (built once)
        def quality_report
          @quality_report ||= Test::Quality.report_for(
            to_rss.items,
            channel_url: @raw_config.dig(:channel, :url).to_s,
            config: Config.from_hash(@raw_config),
            feed_result:,
            pipeline_outcome: @pipeline_outcome,
            probe_native_feed: false
          )
        end
      end

      ##
      # @param raw_config [Hash{Symbol => Object}] feed configuration
      # @param save [Boolean] keep a non-empty feed's config in the {Registry::LocalBundle} (+HTML2RSS_REGISTRY_DIR+)
      # @param id [String, nil] inventory id (see {Registry::LocalBundle#save})
      # @param force [Boolean] replace an existing inventory feed with the same id
      # @return [Result]
      # @raise [InvalidOption] when +id+ or +force+ is given without +save+
      # @raise [LocalFeeds::NotConfiguredError] when +save+ is set and the inventory directory is unset
      def self.call(raw_config, save: false, id: nil, force: false)
        raise InvalidOption, 'id and force need save: true (--save)' if !save && (id || force)

        inventory = LocalFeeds.bundle if save
        outcome, feed_result = FeedPipeline.new(raw_config).to_outcome_and_result
        result = Result.new(raw_config:, pipeline_outcome: outcome, feed_result:)
        inventory && !result.empty? ? result.save_to(inventory, id:, force:) : result
      end
    end
  end
end
