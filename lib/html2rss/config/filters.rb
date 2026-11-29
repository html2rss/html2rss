# frozen_string_literal: true

module Html2rss
  class Config
    ##
    Filters = Data.define(:titles, :urls)

    ##
    # Item-level filters from the top-level +filters+ config: the one owner of the exclusion match rule.
    # titles / urls: lowercase strings an excluded article's title / url contains.
    # Drops articles whose final +title+ or +url+ contains a configured string, case-insensitively (no regex).
    class Filters
      # Fields an exclusion may test.
      FIELDS = %w[title url].freeze

      # @param filters [Hash{Symbol => Object}, nil] validated +filters+ hash
      # @return [Filters]
      def self.from_hash(filters)
        rules = Array(filters&.dig(:exclude)).group_by { _1.fetch(:field).to_s }
        new(titles: needles(rules['title']), urls: needles(rules['url']))
      end

      # @param article [Html2rss::Article]
      # @return [Boolean] whether an exclusion matches the article
      def exclude?(article)
        contains_any?(article.title, titles) || contains_any?(article.url, urls)
      end

      def self.needles(rules) = Array(rules).map { _1.fetch(:contains).downcase }.freeze
      private_class_method :needles

      private

      def contains_any?(value, needles)
        text = value.to_s.downcase
        needles.any? { text.include?(_1) }
      end
    end
  end
end
