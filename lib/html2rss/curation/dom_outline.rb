# frozen_string_literal: true

module Html2rss
  module Curation
    ##
    # Compact outline of a page's repeated containers, for a verb that extracted zero items or (capture)
    # derived no items selector candidate.
    #
    # Owns the candidate shape, ranking and size caps; test and scrape embed it as
    # +payload.dom_outline+ and capture exposes it as +CaptureResult#dom_outline+, so a caller can derive an
    # items selector without fetching the page itself.
    module DomOutline
      # Most candidates an outline lists.
      MAX_CANDIDATES = 20
      # Largest serialized outline, in bytes; trailing (lowest-ranked) candidates are dropped to fit.
      MAX_BYTES = 4096
      # Longest +sample+ and +href+, in characters.
      MAX_SNIPPET = 80
      # Elements too generic to be a container candidate on their own.
      SKIPPED_TAGS = %i[html body head a img span br].freeze
      private_constant :SKIPPED_TAGS
      # Largest page body, in bytes, that is outlined; a bigger page returns no outline.
      MAX_BODY_BYTES = 2 * 1024 * 1024
      # Class tokens that are plain CSS identifiers; anything else would need escaping in a selector.
      PLAIN_CLASS = /\A[A-Za-z_][\w-]*\z/
      private_constant :PLAIN_CLASS

      Group = Struct.new(:selector, :nodes, :chrome)
      private_constant :Group

      class << self
        ##
        # The outline of a fetched page, or nothing when the run found items or the page is not HTML.
        #
        # @param response [RequestService::Response]
        # @param empty [Boolean] whether the run extracted zero items
        # @return [Array<Hash>] see {.call}
        def for_response(response, empty:)
          return [] unless empty && response.html_response?

          call(response.body)
        end

        ##
        # @param body [String] fetched page HTML
        # @return [Array<Hash>] up to {MAX_CANDIDATES} entries with +:selector+, +:count+, +:sample+ and
        #   +:href+, best first (page content before chrome, then groups whose nodes carry a link, then by
        #   repeat count); empty when the page has no repeated container
        def call(body)
          return [] if body.bytesize > MAX_BODY_BYTES

          document = Html::SST::Normalizer.call(body, vocabulary: Vocabulary[nil])
          return [] unless document

          fit(rank(groups(document)).first(MAX_CANDIDATES).map { |group| candidate(group) })
        end

        private

        def groups(document)
          document.root.each_node.reject { |node| SKIPPED_TAGS.include?(node.name) }
                  .group_by { |node| selector_for(node) }
                  .filter_map { |selector, nodes| group(selector, nodes, document.index) if nodes.size > 1 }
        end

        # A group is chrome when its first node sits in page chrome or a utility landmark (nav, aside, footer,
        # menu): the scopes the SST normalizer already assigns each node.
        def group(selector, nodes, index)
          Group.new(selector, nodes, index.ignored_chrome?(nodes.first) || index.peripheral?(nodes.first))
        end

        def selector_for(node)
          node.attrs.class_names.grep(PLAIN_CLASS).sort.unshift(node.name).join('.')
        end

        def rank(groups)
          groups.sort_by do |group|
            [group.chrome ? 1 : 0, group.nodes.first.find(&:link?) ? 0 : 1, -group.nodes.size, group.selector]
          end
        end

        def candidate(group)
          node = group.nodes.first
          link = node.find(&:link?)
          { selector: group.selector, count: group.nodes.size, sample: snippet(node.visible_text),
            href: link && snippet(link.attrs.href) }.compact
        end

        def snippet(text) = text.to_s.gsub(/\s+/, ' ').strip[0, MAX_SNIPPET]

        def fit(candidates)
          candidates.pop while JSON.generate(candidates).bytesize > MAX_BYTES
          candidates
        end
      end
    end
  end
end
