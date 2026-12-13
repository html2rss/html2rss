# frozen_string_literal: true

require 'json'

module Html2rss
  class CLI
    ##
    # Text and JSON rendering for CLI command output (display only; no policy).
    module Render
      # ANSI colors for recon verdict labels in text output.
      VERDICT_COLORS = { build: "\e[32m", defer: "\e[33m" }.freeze

      class << self
        ##
        # @param entries [Array<Html2rss::FeedsDirectory::Entry>]
        # @return [void]
        def feeds(entries)
          return puts('No saved feeds.') if entries.empty?

          entries.each do |entry|
            data = entry.to_h
            puts [data[:id], data[:url], data[:title], data[:saved_at], data[:digest][0, 12],
                  ("invalid: #{data[:invalid]}" if data[:invalid])].compact.join("\t")
          end
        end

        ##
        # @param results [Array<Hash>]
        # @return [void]
        def inspect_cards(results)
          results.each { |data| probe_card(ProbeView.from_wire(data)) }
        end

        ##
        # @param results [Array<Html2rss::Curation::Recon::Result>]
        # @return [void]
        def recon_urls(results)
          results.each { |r| puts r.requested_url }
        end

        ##
        # @param results [Array<Html2rss::Curation::Recon::Result>]
        # @return [void]
        def recon_tsv(results)
          puts %w[verdict status requested_url final_url native_feed notes].join("\t")
          results.each { |r| puts tsv_row(r).join("\t") }
        end

        ##
        # @param results [Array<Html2rss::Curation::Recon::Result>]
        # @return [void]
        def recon_cards(results)
          results.each { |r| probe_card(ProbeView.from_recon(r)) }
        end

        ##
        # @param view [ProbeView]
        # @return [void]
        def probe_card(view) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength, Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
          if view.verdict
            color = VERDICT_COLORS.fetch(view.verdict.to_sym, "\e[31m")
            puts "#{color}[#{view.verdict.to_s.upcase}]\e[0m #{view.requested}"
          else
            puts view.requested
          end
          probe_lines(view)
          if view.alternate_feeds.any?
            hrefs = view.alternate_feeds.filter_map { |f| ProbeView.wire_val(f, :href) }
            puts "        Feeds:    #{hrefs.join(', ')}" if hrefs.any?
          end
          puts "        Feed:     #{view.native_feed}" if view.native_feed
          puts "        Notes:    #{view.notes.join(', ')}" if view.notes.any?
          puts "        Strategy: #{view.strategy}" if view.strategy
          puts ''
        end

        ##
        # @param result [Html2rss::Curation::Test::Result]
        # @param source [String]
        # @return [void]
        def test_card(result, source) # rubocop:disable Metrics/MethodLength, Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
          if result.success
            puts "\e[32m✓ Schema valid\e[0m (#{source})"
            dur = "#{result.duration_seconds}s"
            puts "\e[32m✓ Extracted #{result.item_count} items in #{dur}\e[0m (strategy: #{result.strategy_used})"
            puts "\nChannel: #{result.channel_title} (#{result.channel_url})"
            if result.sample_items.any?
              puts 'Sample items:'
              result.sample_items.each_with_index do |item, i|
                puts "  #{i + 1}. #{"#{item[:published_at]} | " if item[:published_at]}#{item[:title]}"
                puts "     #{item[:url]}"
              end
            end
          else
            $stderr.puts "\e[31m✗ Test failed\e[0m (#{source})" # rubocop:disable Style/StderrPuts
            $stderr.puts "  Error: #{result.error_message}" if result.error_message # rubocop:disable Style/StderrPuts
            result.validation_issues&.each do |issue|
              $stderr.puts "  Schema error #{issue}" # rubocop:disable Style/StderrPuts
            end
          end
        end

        ##
        # @param payload [Object]
        # @return [void]
        def json(payload)
          puts JSON.pretty_generate(payload)
        end

        private

        ##
        # @param result [Html2rss::Curation::Recon::Result]
        # @return [Array<String>]
        def tsv_row(result)
          [
            result.verdict.to_s.upcase, result.status || '-', result.requested_url,
            result.final_url, result.native_feed || '-', result.notes.join('; ')
          ]
        end

        ##
        # @param view [ProbeView]
        # @return [void]
        def probe_lines(view)
          if view.final && view.final != view.requested
            puts "        Final:    #{view.final} (HTTP #{view.status || 'ERR'})"
          end
          puts "        Surface:  #{view.surface} (#{view.articles_count} articles)"
        end
      end
    end
  end
end
