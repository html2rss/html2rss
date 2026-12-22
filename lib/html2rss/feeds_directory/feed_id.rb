# frozen_string_literal: true

module Html2rss
  class FeedsDirectory
    ##
    # Owns what a feeds directory feed id is: the derived default (usable shape is {Config::Validator.registry_id?}).
    module FeedId
      # How {FeedsDirectory#save} picks a feed id when none is given; the CLI, Ruby API and MCP quote it.
      DEFAULT_RULE = "the config's registry.id, else channel.url host and path (query dropped)"

      module_function

      ##
      # The default feed id: URL host plus path, lowercased, e.g. +example.com/news+.
      #
      # @param url [String, nil]
      # @return [String] empty when the URL has no host
      def default(url)
        uri = Html2rss::Url.from_absolute(url)
        slug = "#{uri.host}#{uri.path}".downcase.gsub(%r{[^a-z0-9._/-]+}, '-').squeeze('/')
        slug.gsub(%r{\A[/.-]+|[/.-]+\z}, '')
      rescue Html2rss::InvalidUrl
        ''
      end
    end
  end
end
