# frozen_string_literal: true

module Html2rss
  module Curation
    class Inventory
      ##
      # Owns what an inventory feed id is: the derived default and the usable shape.
      module FeedId
        module_function

        ##
        # The default feed id: URL host plus path, lowercased, e.g. +example.com/news+.
        #
        # @param url [String, nil]
        # @return [String] empty when the URL has no host
        def default(url)
          uri = URI.parse(url.to_s)
          slug = "#{uri.host}#{uri.path}".downcase.gsub(%r{[^a-z0-9._/-]+}, '-').squeeze('/')
          slug.gsub(%r{\A[/.-]+|[/.-]+\z}, '')
        rescue URI::InvalidURIError
          ''
        end

        ##
        # @param id [String]
        # @return [Boolean] a +registry.id+ whose path segments are neither empty nor dot-only
        def usable?(id)
          id.match?(Config::Validator::REGISTRY_ID_FORMAT) && id.split('/', -1).none? { _1.match?(/\A\.*\z/) }
        end
      end
    end
  end
end
