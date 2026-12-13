# frozen_string_literal: true

module Html2rss
  ##
  # The page was fetched but no feed items could be extracted from it: auto fallback exhausted every
  # concrete strategy, or no scraper matched the page. {Error#kind} is +:empty+.
  class NoItemsError < Error
    ##
    # @param message [String, nil] summary; defaults to one built from +attempts+
    # @param attempts [Array<Hash{Symbol => Object}>] tier attempt diagnostics
    # @param surface_category [Symbol, nil] page surface classification ({AutoSource::SurfaceCategory})
    # @param guidance [String, nil] caller-composed guidance appended to the message
    # @param dom_outline [Array<Hash>] repeated containers of the empty page ({Curation::DomOutline})
    def initialize(message = nil, attempts: [], surface_category: nil, guidance: nil, dom_outline: [])
      @attempts = attempts
      @surface_category = surface_category
      @dom_outline = dom_outline
      super([message || attempts_summary, guidance].compact.join(' '))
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

    def attempts_summary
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
