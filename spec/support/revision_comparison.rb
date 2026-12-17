# frozen_string_literal: true

require 'digest'
require 'json'
require_relative 'auto_source_corpus'

##
# Dev tooling behind bin/compare-revisions: runs saved pages through {Html2rss::AutoSource}
# offline (via {AutoSourceCorpus.auto_source}, the single runner) and diffs two revisions' results.
#
# A pages directory holds saved page files plus a +manifest.tsv+ of tab-separated
# +file+ and +url+ lines (blank lines and +#+ comments ignored); the url is the page's base URL.
# Saved page files must be UTF-8 (see {AutoSourceCorpus}).
module RevisionComparison # rubocop:disable Metrics/ModuleLength -- run, diff and report of one comparison tool
  MANIFEST = 'manifest.tsv'

  # One manifest entry.
  Page = Data.define(:file, :url)

  # Thread-local set of feed item identities a page copy was merged into, while a page runs.
  MERGED = :revision_comparison_merged

  ##
  # One page run on one revision: admitted items (URL => title), Cleanup drop tallies,
  # wall time, the error message when the run raised, and the native feed split when the
  # feed contributed: +[feed items, page items added, merged items]+ (merged is nil on a
  # revision without {Html2rss::Article#merge}). +details+ maps each item URL to +[image URL or nil,
  # description digest or nil]+ (see {RevisionComparison.digest}).
  Run = Data.define(:items, :drops, :wall_ms, :error, :feed, :details) do
    # +details+ is optional, so other tools building runs by hand (bin/language-check) keep working.
    def initialize(details: {}, **fields) = super

    # @param hash [Hash{String => Object}] a parsed {#to_h} document
    # @return [Run]
    def self.from_h(hash) = new(**hash.slice(*members.map(&:to_s)).transform_keys(&:to_sym))
  end

  ##
  # Records which native feed items absorbed a page copy, so the report can count merged items
  # without adding hooks to lib/. Installed only on revisions whose Article can merge.
  module MergeProbe
    def merge(other)
      feed = Html2rss::AutoSource::Scraper::NativeFeed
      Thread.current[MERGED]&.add(url.article_identity) if scraper == feed && other.scraper != feed
      super
    end
  end

  ##
  # Base-versus-head comparison for one page.
  Diff = Data.define(:page, :base, :head) do
    # @return [Boolean] whether either revision raised on the page (its item changes are not comparable)
    def errored? = !(base.error || head.error).nil?

    # @return [Hash{String => String}] items only head admits
    def gained = head.items.except(*base.items.keys)

    # @return [Hash{String => String}] items only base admits
    def lost = base.items.except(*head.items.keys)

    # @return [Array<Array(String, String, String)>] +[url, base title, head title]+ for shared items
    def title_changes
      head.items.slice(*base.items.keys).filter_map do |url, to|
        from = base.items.fetch(url)
        [url, from, to] unless from == to
      end
    end

    # @return [Array<Array(String, String, String)>] +[url, base image, head image]+ for shared items whose
    #   image differs; a missing image shows as +-+
    def image_changes = detail_changes(0)

    # @return [Array<Array(String, String, String)>] +[url, base digest, head digest]+ for shared items whose
    #   description differs
    def description_changes = detail_changes(1)

    # @return [Hash{String => Array(Integer, Integer)}] reason => +[base, head]+ Cleanup drop tally
    def drop_tallies
      reasons = (base.drops.keys | head.drops.keys).sort
      reasons.to_h { [_1, [base.drops.fetch(_1, 0), head.drops.fetch(_1, 0)]] }
    end

    private

    def detail_changes(slot)
      (head.items.keys & base.items.keys).filter_map do |url|
        from, to = [base, head].map { _1.details.dig(url, slot) }
        [url, from || '-', to || '-'] unless from == to
      end
    end
  end

  class << self
    # @param text [String] manifest contents
    # @return [Array<Page>]
    def parse_manifest(text)
      text.each_line(chomp: true).filter_map do |line|
        next if line.strip.empty? || line.start_with?('#')

        file, url = line.split("\t", 2)
        raise ArgumentError, "manifest line needs '<file>\\t<url>': #{line.inspect}" unless file && url

        Page.new(file: file.strip, url: url.strip)
      end
    end

    # @param dir [String] pages directory
    # @param limit [Integer, nil] keep only the first +limit+ pages
    # @return [Array<Page>]
    def load_pages(dir, limit: nil)
      pages = parse_manifest(File.read(File.join(dir, MANIFEST)))
      limit ? pages.first(limit) : pages
    end

    # Runs every page on the revision whose +lib/+ is loaded. Called inside the per-revision worker.
    #
    # @param pages [Array<Page>]
    # @param dir [String] pages directory
    # @param responses [#follow_up, nil] session serving saved follow-up responses (see SavedResponses);
    #   nil runs with no request session, so follow-up tiers are skipped
    # @return [Array<Run>] one per page, in order
    def measure(pages, dir, responses: nil) = pages.map { measure_page(_1, dir, responses) }

    # @param pages [Array<Page>]
    # @param base_runs [Array<Run>]
    # @param head_runs [Array<Run>]
    # @return [Array<Diff>]
    def diffs(pages, base_runs, head_runs)
      pages.zip(base_runs, head_runs).map { |page, base, head| Diff.new(page:, base:, head:) }
    end

    # @param diffs [Array<Diff>]
    # @param labels [Array<String>] +[base, head]+ revision labels
    # @return [String] per-page report plus a totals line
    def report(diffs, labels)
      [
        "compare-revisions #{labels.first} -> #{labels.last} (#{diffs.size} pages)",
        *diffs.map { page_block(_1) },
        totals_line(diffs)
      ].join("\n")
    end

    private

    def measure_page(page, dir, responses)
      started = now
      items, drops, feed, details = extract(page, dir, responses)
      Run.new(items:, drops:, wall_ms: ((now - started) * 1000).round(2), error: nil, feed:, details:)
    rescue StandardError => error
      Run.new(items: {}, drops: {}, wall_ms: 0.0, error: "#{error.class}: #{error.message}", feed: nil, details: {})
    ensure
      Thread.current[MERGED] = nil
    end

    def extract(page, dir, responses) # rubocop:disable Metrics/AbcSize
      merged = install_merge_probe
      source = AutoSourceCorpus.auto_source(path: File.join(dir, page.file), url: page.url, request_session: responses)
      articles = source.articles
      [articles.to_h { [_1.url.to_s, _1.title.to_s] }, source.admission_drops, feed_split(articles, merged),
       articles.to_h { [_1.url.to_s, [_1.image&.to_s, digest(_1.description)]] }]
    end

    # @param text [String, nil] an item description
    # @return [String, nil] a short marker of its content: size and a hash prefix, nil for no description
    def digest(text) = text && "#{text.size}c #{Digest::SHA1.hexdigest(text)[0, 8]}"

    # @return [Set, nil] the merged identities of this run, nil when the revision cannot merge
    def install_merge_probe
      return unless Html2rss::Article.method_defined?(:merge)

      Html2rss::Article.prepend(MergeProbe) unless Html2rss::Article.include?(MergeProbe)
      Thread.current[MERGED] = Set.new
    end

    def feed_split(articles, merged)
      feed, page = articles.partition { _1.scraper == Html2rss::AutoSource::Scraper::NativeFeed }
      return if feed.empty?

      [feed.size, page.size, merged&.then { |ids| feed.count { ids.include?(_1.url.article_identity) } }]
    end

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def page_block(diff) = ["#{diff.page.file}  #{diff.page.url}", *detail_lines(diff)].join("\n")

    def detail_lines(diff)
      [
        "  items  #{diff.base.items.size} -> #{diff.head.items.size}",
        *feed_lines(diff), *error_lines(diff), *change_lines(diff), *drop_lines(diff),
        "  wall   #{wall([diff.base])} -> #{wall([diff.head])}"
      ]
    end

    # Pages where a native feed contributed on either side: feed items, page items added, merged items.
    def feed_lines(diff)
      return [] unless diff.base.feed || diff.head.feed

      ["  feed   #{feed_cells(diff.base.feed)} -> #{feed_cells(diff.head.feed)}"]
    end

    def feed_cells(split)
      feed, page, merged = split || [0, 0, 0]
      "feed #{feed} page #{page} merged #{merged || '-'}"
    end

    def error_lines(diff)
      { 'base' => diff.base, 'head' => diff.head }.filter_map do |side, run|
        "  error  #{side}: #{run.error}" if run.error
      end
    end

    def change_lines(diff)
      [*item_lines('lost', diff.lost), *item_lines('gained', diff.gained), *title_lines(diff),
       *value_lines('image', diff.image_changes), *value_lines('desc', diff.description_changes)]
    end

    def value_lines(label, changes)
      changes.flat_map { |url, from, to| ["  #{label.ljust(6)} #{url}", "           - #{from}", "           + #{to}"] }
    end

    def item_lines(label, items) = items.map { |url, title| "  #{label.ljust(6)} #{url}  #{title.inspect}" }

    def title_lines(diff)
      diff.title_changes.flat_map do |url, from, to|
        ["  title  #{url}", "           - #{from.inspect}", "           + #{to.inspect}"]
      end
    end

    def drop_lines(diff) = diff.drop_tallies.map { |reason, (from, to)| "  drops  #{reason}: #{from} -> #{to}" }

    # Pages that errored in either revision count as +errored+, not as lost or gained items.
    def totals_line(diffs) # rubocop:disable Metrics/AbcSize
      errored, comparable = diffs.partition(&:errored?)
      counts = ["lost #{comparable.sum { _1.lost.size }}", "gained #{comparable.sum { _1.gained.size }}",
                "retitled #{comparable.sum { _1.title_changes.size }}",
                "image-changed #{comparable.sum { _1.image_changes.size }}",
                "desc-changed #{comparable.sum { _1.description_changes.size }}", "errored #{errored.size}"]
      ['TOTAL', items_total(diffs), *counts, wall_total(diffs)].join('  ')
    end

    def items_total(diffs) = "items #{diffs.sum { _1.base.items.size }} -> #{diffs.sum { _1.head.items.size }}"

    def wall_total(diffs) = "wall #{wall(diffs.map(&:base))} -> #{wall(diffs.map(&:head))}"

    def wall(runs) = "#{runs.sum(&:wall_ms).round(2)}ms"
  end
end
