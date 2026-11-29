# frozen_string_literal: true

module Html2rss
  class Config
    ##
    # Item-level filters from the top-level +filters+ config: the one owner of the exclusion match rule.
    Filters = Data.define(:exclusions)

    ##
    # Drops articles whose final +title+ or +url+ contains a configured string, case-insensitively (no regex).
    class Filters
      # Fields an exclusion may test.
      FIELDS = %w[title url].freeze

      # @param filters [Hash{Symbol => Object}, nil] validated +filters+ hash
      # @return [Filters]
      def self.from_hash(filters)
        rules = Array(filters&.dig(:exclude)).map do |rule|
          [rule.fetch(:field).to_s, rule.fetch(:contains).to_s.downcase]
        end
        new(exclusions: rules.freeze)
      end

      # @param article [Html2rss::Article]
      # @return [Boolean] whether an exclusion matches the article
      def exclude?(article)
        exclusions.any? { |field, needle| article.public_send(field).to_s.downcase.include?(needle) }
      end
    end
  end
end
