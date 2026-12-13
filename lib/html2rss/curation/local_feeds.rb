# frozen_string_literal: true

module Html2rss
  module Curation
    ##
    # Where the feeds an agent ships with +apply(save: true)+ live: the {FeedsDirectory} in
    # +$HTML2RSS_REGISTRY_DIR+. CLI, MCP and the Ruby facade reach the directory only through here.
    module LocalFeeds
      # Environment variable naming the feeds directory.
      ENV_KEY = 'HTML2RSS_REGISTRY_DIR'

      # Raised when +HTML2RSS_REGISTRY_DIR+ is unset: an environment problem (kind +environment+), not a caller option.
      class NotConfigured < Html2rss::EnvironmentError; end

      module_function

      ##
      # @return [Boolean] whether the feeds directory is configured (never its path)
      def configured? = !ENV.fetch(ENV_KEY, '').strip.empty?

      ##
      # @return [FeedsDirectory] the directory in +HTML2RSS_REGISTRY_DIR+
      # @raise [NotConfigured] when it is unset
      def feeds_directory
        raise NotConfigured, "Set #{ENV_KEY} to a writable directory to keep a feeds directory." unless configured?

        FeedsDirectory.new(ENV.fetch(ENV_KEY).strip)
      end
    end
  end
end
