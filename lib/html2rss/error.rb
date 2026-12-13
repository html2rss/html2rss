# frozen_string_literal: true

module Html2rss
  # The Html2rss::Error base class.
  class Error < StandardError
    # Upstream transport_meta keys promoted into error diagnostics.
    TRANSPORT_META_KEYS = %i[request_id strategy_used render_ms error_category timeout_phase].freeze

    class << self
      ##
      # Builds a sparse diagnostics hash from attempt hashes and optional error metadata.
      #
      # @param attempts [Array<Hash>, nil] tier attempt diagnostics
      # @param transport_meta [Hash, nil] direct error transport metadata
      # @param timeout_phase [String, nil] timeout stage when known
      # @param surface_category [Symbol, nil] page surface classification when known
      # @return [Hash{Symbol => Object}]
      def diagnostics_from_attempts(attempts, transport_meta: nil, timeout_phase: nil, surface_category: nil)
        list = Array(attempts)
        meta = list.filter_map { |item| item[:transport_meta] || item['transport_meta'] }.last || transport_meta
        fields = extract_transport_fields(meta)
        fields[:timeout_phase] ||= timeout_phase
        fields[:surface_category] = surface_category
        { strategy_attempts: (list if list.any?), **fields }.compact
      end

      private

      def extract_transport_fields(meta)
        return {} unless meta

        TRANSPORT_META_KEYS.to_h { |key| [key, meta[key] || meta[key.to_s]] }
      end
    end

    # @return [Array<Hash{Symbol => Object}>, nil] tier attempt diagnostics when set by AutoStrategy
    attr_accessor :attempts

    # @return [Hash{String => Object}, nil] allowlisted upstream transport telemetry when attached
    attr_accessor :transport_meta

    ##
    # Stable failure classification, overridden per error class.
    #
    # @return [Symbol] one of {ErrorKind::ALL}'s keys
    def kind = :other

    ##
    # @return [Boolean] whether repeating the same request may succeed (derived from {#kind})
    def retryable? = ErrorKind[kind].retryable?

    # @return [String, nil] scrape-api timeout stage when known (overridden by RequestTimedOut)
    def timeout_phase; end

    # @return [Symbol, nil] surface classification when known (overridden by NoFeedItemsExtracted)
    def surface_category; end

    ##
    # Sparse telemetry hash for observability consumers.
    #
    # @return [Hash{Symbol => Object}]
    def diagnostics
      self.class.diagnostics_from_attempts(
        attempts,
        transport_meta:,
        timeout_phase:,
        surface_category:
      )
    end
  end

  # Raised when a caller-supplied option value is malformed or out of range.
  class InvalidOption < Error
    # @return [Symbol]
    def kind = :config
  end

  # Raised when auto fallback exhausts all concrete tiers and extractors find no feed items.
  class NoFeedItemsExtracted < Error
    ##
    # @param attempts [Array<Hash{Symbol => Object}>] tier attempt diagnostics
    # @param surface_category [Symbol, nil] optional Scraper surface classification
    # @param guidance [String, nil] caller-composed guidance appended to the message
    # @param dom_outline [Array<Hash>] repeated containers of the empty page ({Curation::DomOutline})
    def initialize(attempts:, surface_category: nil, guidance: nil, dom_outline: [])
      @attempts = attempts
      @surface_category = surface_category
      @dom_outline = dom_outline
      super([base_message, guidance].compact.join(' '))
    end

    # @return [Array<Hash{Symbol => Object}>] tier attempt diagnostics
    attr_reader :attempts

    # @return [Symbol, nil] surface classification when a response body was available
    attr_reader :surface_category

    # @return [Array<Hash>] repeated containers of the empty page; empty when the page was not HTML
    attr_reader :dom_outline

    # @return [Symbol]
    def kind = :empty

    ##
    # @return [Hash{Symbol => Object}] the base diagnostics plus +:dom_outline+ when the page had one
    def diagnostics = dom_outline.empty? ? super : super.merge(dom_outline:)

    private

    def base_message
      summaries = attempts.map do |attempt|
        count = attempt[:items_count]
        details = count.nil? ? "#{attempt[:error_class]} error" : "#{count} items"
        "#{attempt[:strategy]} (#{details})"
      end.join(', ')

      "No feed items extracted after auto fallback across strategies: #{summaries}. " \
        'Try a more specific listing URL or provide explicit selectors.'
    end
  end
end
