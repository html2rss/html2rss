# frozen_string_literal: true

module Html2rss
  module Curation
    ##
    # Where the feeds an agent ships with +apply(save: true)+ live: the {Registry::LocalBundle} in
    # +$HTML2RSS_REGISTRY_DIR+. CLI, MCP and the Ruby facade reach the bundle only through here.
    module LocalFeeds
      # Environment variable naming the bundle directory.
      ENV_KEY = 'HTML2RSS_REGISTRY_DIR'

      # Raised when +HTML2RSS_REGISTRY_DIR+ is unset: an environment problem, not a caller option.
      class NotConfiguredError < Html2rss::Error; end

      module_function

      ##
      # @return [Boolean] whether the bundle directory is configured (never its path)
      def configured? = !ENV.fetch(ENV_KEY, '').strip.empty?

      ##
      # @return [Registry::LocalBundle] the bundle in +HTML2RSS_REGISTRY_DIR+
      # @raise [NotConfiguredError] when it is unset
      def bundle
        raise NotConfiguredError, "Set #{ENV_KEY} to a writable directory to keep a feed inventory." unless configured?

        Registry::LocalBundle.new(ENV.fetch(ENV_KEY).strip)
      end
    end
  end
end
