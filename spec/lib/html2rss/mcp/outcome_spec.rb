# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::MCP::Outcome do
  describe Html2rss::MCP::Outcome::NextStep do
    it 'exposes the closed set of wire names from Playbook guidance' do
      expect(described_class::ALL.keys.map(&:to_s)).to contain_exactly(
        'done', 'inspect', 'recon', 'validate', 'apply',
        'scrape', 'capture', 'read_runtime', 'test', 'stop'
      )
    end

    it 'cannot be built with an unknown name' do
      expect { described_class[:retry_invalid] }
        .to raise_error(Html2rss::InvalidOption, /unknown next_step/)
    end

    it 'owns guidance copy on each named instance' do
      expect(described_class[:inspect].guidance).to include('inspect')
    end
  end

  describe Html2rss::MCP::Outcome::Playbook do
    it 'owns server instructions with bare verb tool names', :aggregate_failures do
      expect(described_class.instructions).to include('→ scrape').and include('→ capture → test → apply')
      expect(described_class.instructions).to include('payload.scrape_url', 'payload.entry_resolution')
    end

    it 'embeds auto strategy guidance in scrape_webpage_prompt' do
      prompt = described_class.scrape_webpage_prompt('https://example.com')

      expect(prompt).to include('https://example.com', 'strategy auto', 'payload.items')
    end

    it 'embeds the enhance default in capture_feed_config_prompt' do
      prompt = described_class.capture_feed_config_prompt('https://example.com')

      expect(prompt).to include('suggested_channel_url', 'enhance defaults to true')
    end

    describe '.guidance' do
      it 'is the step copy alone without a reason' do
        expect(described_class.guidance(Html2rss::MCP::Outcome::NextStep[:capture]))
          .to eq(described_class::GUIDANCE.fetch(:capture))
      end

      it 'appends the reason the step was chosen' do
        expect(described_class.guidance(Html2rss::MCP::Outcome::NextStep[:stop], :not_html))
          .to eq("#{described_class::GUIDANCE.fetch(:stop)} #{described_class::REASONS.fetch(:not_html)}")
      end
    end

    describe '.recon_guidance' do
      it 'appends scheme downgrade hint' do
        result = instance_double(Html2rss::Curation::Recon::Result, scheme_downgrade: true)
        next_step = Html2rss::MCP::Outcome::NextStep[:capture]

        expect(described_class.recon_guidance(result, next_step))
          .to include('HTTPS→HTTP downgrade', next_step.guidance)
      end

      it 'returns next_step guidance when scheme is not downgraded' do
        result = instance_double(Html2rss::Curation::Recon::Result, scheme_downgrade: false)
        next_step = Html2rss::MCP::Outcome::NextStep[:capture]

        expect(described_class.recon_guidance(result, next_step)).to eq(next_step.guidance)
      end
    end
  end

  describe '.scrape' do
    let(:items) { [{ title: 'A', url: 'https://example.com/a' }] }

    it 'succeeds with next_step done when articles are present', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- payload keys are one story
      outcome = described_class.scrape(
        items:, requested_strategy: :auto, channel_title: 'Channel', scrape_url: 'https://example.com/',
        botasaurus_configured: false
      )

      expect(outcome.ok).to be(true)
      expect(outcome.next_step.name).to eq(:done)
      expect(outcome.payload).to include(
        items:, total: 1, requested_strategy: 'auto', channel_title: 'Channel'
      )
      expect(outcome.payload).not_to have_key(:admission_drops)
    end

    context 'when max_pages was requested' do
      let(:read) do
        lambda do |**wire|
          described_class.scrape(items:, requested_strategy: :auto, channel_title: 'C', botasaurus_configured: false,
                                 scrape_url: 'https://example.com/', max_pages: 3, limit: 50, **wire)
        end
      end

      it 'names payload.pages_read in the guidance when the pages ran out below the limit', :aggregate_failures do
        outcome = read.call(pages_read: 2)

        expect(outcome.payload).to include(pages_read: 2)
        expect(outcome.guidance).to include('Read 2 of 3 requested pages (payload.pages_read)', '--max-requests')
        expect(outcome.guidance).not_to include('raise max_requests')
      end

      it 'stays quiet when all pages were read or the limit was reached', :aggregate_failures do
        expect(read.call(pages_read: 3).guidance).not_to include('payload.pages_read')
        expect(read.call(pages_read: 2, limit: 1).guidance).not_to include('payload.pages_read')
      end

      it 'carries no pages_read without max_pages', :aggregate_failures do
        outcome = read.call(pages_read: 0, max_pages: nil)

        expect(outcome.payload).not_to have_key(:pages_read)
        expect(outcome.guidance).not_to include('payload.pages_read')
      end
    end

    describe 'effective page' do
      let(:resolution) { { applied: true, probe_count: 5, reason: :winner, winner_score: 750 } }
      let(:base) { { items:, requested_strategy: :auto, channel_title: 'C', botasaurus_configured: true } }

      it 'always carries scrape_url and omits empty extras by default' do
        outcome = described_class.scrape(**base, scrape_url: 'https://example.com/', admission_drops: {})

        expect(outcome.payload).to eq(items:, total: 1, requested_strategy: 'auto', channel_title: 'C',
                                      scrape_url: 'https://example.com/')
      end

      it 'carries entry_resolution when given' do
        payload = described_class.scrape(**base, scrape_url: 'https://example.com/index~atom.xml',
                                                 entry_resolution: resolution).payload

        expect(payload).to include(scrape_url: 'https://example.com/index~atom.xml', entry_resolution: resolution)
      end

      it 'keeps the done guidance' do
        expect(described_class.scrape(**base, scrape_url: 'https://example.com/').guidance)
          .to eq(described_class::Playbook::GUIDANCE.fetch(:done))
      end
    end

    {
      'auto with Botasaurus configured' => [:auto, true, :stop, :browser_exhausted],
      'botasaurus with Botasaurus configured' => [:botasaurus, true, :stop, :browser_exhausted],
      'default with Botasaurus configured' => [:default, true, :inspect, nil],
      'auto with Botasaurus unset' => [:auto, false, :inspect, nil],
      'default with Botasaurus unset' => [:default, false, :inspect, nil]
    }.each do |label, (strategy, configured, step, reason)|
      it "keeps ok true and points at #{step} when empty after #{label}", :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one envelope
        outcome = described_class.scrape(
          items: [], requested_strategy: strategy, channel_title: 'Channel', scrape_url: 'https://example.com/',
          botasaurus_configured: configured
        )

        expect(outcome).to have_attributes(ok: true, next_step: have_attributes(name: step))
        expect(outcome.guidance).to eq(
          described_class::Playbook.guidance(described_class::NextStep[step], reason)
        )
      end
    end

    it 'includes admission_drops only when present' do
      outcome = described_class.scrape(
        items:, requested_strategy: :auto, channel_title: 'Channel',
        admission_drops: { 'credit' => 1 }, scrape_url: 'https://example.com/', botasaurus_configured: true
      )

      expect(outcome.payload[:admission_drops]).to eq('credit' => 1)
    end
  end

  describe '.inspect_report' do
    let(:html) { { html_response: true, strategy: :default } }

    {
      'alternates are present' =>
        [{ alternate_feeds: [{ href: 'https://example.com/feed.xml' }] }, true, :recon, nil],
      'extractable articles are present' => [{ articles_count: 3 }, true, :capture, nil],
      'the response is not HTML' => [{ html_response: false, content_type: 'application/pdf' }, true, :stop, :not_html],
      'the surface is unsupported' => [{ surface_category: 'unsupported_surface' }, true, :stop, :unreadable_surface],
      'the surface category is a symbol' => [{ surface_category: :high_entropy_surface }, true, :stop,
                                             :unreadable_surface],
      'the surface category says blocked' => [{ surface_category: :blocked_surface }, true, :scrape, :js_shell],
      'a static page reports false shell facts' =>
        [{ likely_js_shell: false, blocked_surface: false, surface_category: 'listing' }, true, :capture,
         :static_empty],
      'the surface category is missing' => [{}, true, :capture, :static_empty],
      'the page is a JS shell and Botasaurus is configured' => [{ likely_js_shell: true }, true, :scrape, :js_shell],
      'the page is blocked and Botasaurus is unset' =>
        [{ blocked_surface: true }, false, :read_runtime, :browser_missing],
      'Botasaurus already ran on a JS shell' =>
        [{ likely_js_shell: true, strategy: :botasaurus }, true, :stop, :browser_exhausted],
      'the page is static and empty' => [{ surface_category: 'listing' }, true, :capture, :static_empty]
    }.each do |label, (data, configured, step, reason)|
      it "points at #{step} when #{label}", :aggregate_failures do
        outcome = described_class.inspect_report(report: report(**html, **data), botasaurus_configured: configured)

        expect(outcome).to have_attributes(ok: true, next_step: have_attributes(name: step))
        expect(outcome.guidance).to eq(described_class::Playbook.guidance(described_class::NextStep[step], reason))
      end
    end

    it 'treats a missing strategy as not Botasaurus' do
      outcome = described_class.inspect_report(report: report(html_response: true, likely_js_shell: true),
                                               botasaurus_configured: true)

      expect(outcome.next_step.name).to eq(:scrape)
    end

    it 'reads a missing html_response fact as not HTML' do
      outcome = described_class.inspect_report(report:, botasaurus_configured: true)

      expect(outcome.next_step.name).to eq(:stop)
    end
  end

  describe '.recon' do
    it 'points at done when verdict is defer (native feed)' do
      outcome = described_class.recon(
        result: recon_result(verdict: :defer, native_feed: 'https://example.com/feed.xml')
      )

      expect(outcome).to have_attributes(ok: true, next_step: have_attributes(name: :done))
    end

    it 'points at capture when verdict is build' do
      outcome = described_class.recon(result: recon_result(verdict: :build))

      expect(outcome.next_step.name).to eq(:capture)
    end

    it 'points at scrape when verdict is drop' do
      outcome = described_class.recon(result: recon_result(verdict: :drop, articles_count: 0))

      expect(outcome.next_step.name).to eq(:scrape)
    end
  end

  describe 'the auto_source draft clause' do
    it 'appears in the server instructions and the capture prompt', :aggregate_failures do
      clause = described_class::Playbook::AUTO_SOURCE_DRAFT_CLAUSE

      expect(described_class::Playbook.instructions).to include(clause)
      expect(described_class::Playbook.capture_feed_config_prompt('https://example.com')).to include(clause)
    end
  end

  describe '.capture' do
    let(:base) do
      { config: {}, yaml: "channel:\n  url: https://example.com\n", articles_count: 3, has_selectors: true,
        channel_title: 'Example', segment_strategy: nil }
    end
    let(:capture) do
      lambda do |requested_strategy: 'auto', pages: {}, **fields|
        described_class.capture(result: Html2rss::Curation::Capture::CaptureResult.new(**base, **fields),
                                requested_strategy:, **pages)
      end
    end

    it 'reports pages_read and names it in the guidance when pages ran out below the limit', :aggregate_failures do
      outcome = capture.call(pages_read: 1, pages: { max_pages: 3 })

      expect(outcome.payload).to include(pages_read: 1)
      expect(outcome.guidance).to include('Read 1 of 3 requested pages (payload.pages_read)', 'raise max_requests')
    end

    it 'points at test when the draft has articles and selectors' do
      outcome = capture.call

      expect(outcome).to have_attributes(ok: true, next_step: have_attributes(name: :test))
    end

    it 'points at done when native_feed is detected', :aggregate_failures do
      outcome = capture.call(native_feed: 'https://example.com/feed.xml')

      expect(outcome).to have_attributes(ok: true, next_step: have_attributes(name: :done))
      expect(outcome.payload[:native_feed]).to eq('https://example.com/feed.xml')
    end

    it 'stops when articles_count is zero' do
      outcome = capture.call(articles_count: 0)

      expect(outcome).to have_attributes(next_step: have_attributes(name: :stop),
                                         guidance: include(described_class::Playbook::REASONS.fetch(:capture_unusable)))
    end

    it 'points at test for an auto_source draft with no selectors', :aggregate_failures do
      outcome = capture.call(has_selectors: false, config: { auto_source: {} })

      expect(outcome.next_step.name).to eq(:test)
      expect(outcome.guidance).not_to include(described_class::Playbook::REASONS.fetch(:capture_scrape_only))
    end

    it 'still points at scrape when a selectorless draft also carries selectors config', :aggregate_failures do
      outcome = capture.call(has_selectors: false, config: { auto_source: {}, selectors: {} })

      expect(outcome.next_step.name).to eq(:scrape)
    end

    it 'points at scrape when articles exist but selectors are missing', :aggregate_failures do
      outcome = capture.call(has_selectors: false)

      expect(outcome.next_step.name).to eq(:scrape)
      expect(outcome.guidance).to include(described_class::Playbook::REASONS.fetch(:capture_scrape_only))
    end

    it 'puts YAML inside payload rather than as the whole result' do
      outcome = capture.call

      expect(outcome.payload[:yaml]).to include('channel:')
    end

    it 'emits only the base payload keys when no optional draft fields are given', :aggregate_failures do
      outcome = capture.call

      expect(outcome.payload).to eq(
        yaml: base[:yaml], articles_count: 3, has_selectors: true,
        channel_title: 'Example', requested_strategy: 'auto'
      )
    end

    it 'emits every optional draft field with its wire form when given', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- full wire payload
      outcome = capture.call(
        requested_strategy: :auto, segment_strategy: :rss, selected_strategy: 'html',
        admission_drops: { 'credit' => 1 }, native_feed: URI('https://example.com/feed.xml'),
        suggested_channel_url: URI('https://example.com/')
      )

      expect(outcome.payload).to eq(
        yaml: base[:yaml], articles_count: 3, has_selectors: true, channel_title: 'Example',
        requested_strategy: 'auto', segment_strategy: 'rss', selected_strategy: 'html',
        admission_drops: { 'credit' => 1 }, native_feed: 'https://example.com/feed.xml',
        suggested_channel_url: 'https://example.com/'
      )
    end

    describe 'default registry id hint' do
      let(:queried_config) do
        { registry: { id: 'example.com/list' }, channel: { url: 'https://example.com/list?page=2' } }
      end
      let(:unhinted_configs) do
        [{ registry: { id: 'example.com/list' }, channel: { url: 'https://example.com/list' } },
         { channel: { url: 'https://example.com/list?page=2' } },
         { registry: { id: 'example.com/list' } },
         { registry: { id: 'example.com/list' }, channel: { url: 'http://exa mple.com/?x=1' } }]
      end
      let(:hint) do
        "#{described_class::NextStep[:test].guidance} The URL has a query string that payload.registry_id " \
          '(example.com/list) drops: pass `id` to capture when another feed from this site shares that path.'
      end

      it 'appends the id hint when the id was derived from a URL with a query string', :aggregate_failures do
        outcome = capture.call(config: queried_config)

        expect(outcome.guidance).to eq(hint)
        expect(outcome.payload[:registry_id]).to eq('example.com/list')
      end

      it 'skips the hint when the caller supplied the id' do
        result = Html2rss::Curation::Capture::CaptureResult.new(**base, config: queried_config)
        outcome = described_class.capture(result:, requested_strategy: 'auto', id_supplied: true)

        expect(outcome.guidance).to eq(described_class::NextStep[:test].guidance)
      end

      it 'skips the hint when the URL has no query string or the config has no id or url', :aggregate_failures do
        unhinted_configs.each do |config|
          expect(capture.call(config:).guidance).to eq(described_class::NextStep[:test].guidance)
        end
      end
    end

    it 'keeps the draft ok and points at test when native_feed is absent', :aggregate_failures do
      outcome = capture.call(articles_count: 1, has_selectors: true)

      expect(outcome).to have_attributes(ok: true, guidance: described_class::NextStep[:test].guidance)
    end
  end

  describe 'batch verbs' do
    let(:batch_result) { Html2rss::Curation::Batch::BatchResult }
    let(:timed_out) { Html2rss::RequestService::RequestTimedOut.new('slow') }
    let(:ok_row) { { url: 'https://example.com/a', ok: true, items_count: 1 } }
    let(:failed_row) { { url: 'https://example.com/b', ok: false, error: 'slow' } }

    describe '.batch_scrape' do
      it 'is done with the plain guidance when every URL succeeded', :aggregate_failures do
        outcome = described_class.batch_scrape(batch_result.new(total: 1, successful: 1, results: [ok_row]))

        expect(outcome).to have_attributes(ok: true, next_step: have_attributes(name: :done),
                                           guidance: described_class::NextStep[:done].guidance)
        expect(outcome.payload).to eq(total: 1, successful: 1, results: [ok_row])
      end

      it 'stays done but counts the failures and sends the agent to each row when some failed', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one envelope
        outcome = described_class.batch_scrape(
          batch_result.new(total: 2, successful: 1, results: [ok_row, failed_row], errors: [nil, timed_out])
        )

        expect(outcome).to have_attributes(ok: true, next_step: have_attributes(name: :done))
        expect(outcome.guidance).to eq(
          "#{described_class::NextStep[:done].guidance} 1 of 2 URLs failed: read each failed row's next_step."
        )
      end

      it 'gives a failed row the single-URL error fields and next_step', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one row
        outcome = described_class.batch_scrape(
          batch_result.new(total: 2, successful: 1, results: [ok_row, failed_row], errors: [nil, timed_out])
        )
        single = described_class.from_error(timed_out, url: failed_row[:url])

        expect(outcome.payload[:results].first).to eq(ok_row)
        expect(outcome.payload[:results].last).to eq(
          failed_row.merge(single.payload, next_step: single.next_step.name.to_s)
        )
        expect(outcome.payload[:results].last).to include(class: 'Html2rss::RequestService::RequestTimedOut',
                                                          next_step: 'inspect', url: failed_row[:url], error: 'slow')
        expect(outcome.payload[:results].last).not_to have_key(:guidance)
      end

      it 'keeps the requested url on a failed row whose error knows its entry url', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one row
        entry = Html2rss::Url.from_absolute('https://example.com/landing')
        refused = Html2rss::RequestService::BlockedSurfaceDetected.new('HTTP 403', status: 403, url: entry)
        outcome = described_class.batch_scrape(
          batch_result.new(total: 2, successful: 1, results: [ok_row, failed_row], errors: [nil, refused])
        )

        expect(outcome.payload[:results].last).to include(url: failed_row[:url], entry_url: entry.to_s, status: 403)
      end

      it 'keeps the scrape step when no URL succeeded', :aggregate_failures do
        outcome = described_class.batch_scrape(
          batch_result.new(total: 1, successful: 0, results: [failed_row], errors: [timed_out])
        )

        expect(outcome).to have_attributes(ok: true, next_step: have_attributes(name: :scrape),
                                           guidance: described_class::NextStep[:scrape].guidance)
      end
    end

    describe '.batch_inspect' do
      let(:rows) do
        [{ requested_url: 'https://example.com/a', status: 200, articles_count: 2, html_response: true },
         { requested_url: 'https://example.com/b', status: 200, articles_count: 0, html_response: false }]
      end

      it 'gives each row the next_step a single inspect would give', :aggregate_failures do
        outcome = described_class.batch_inspect(batch_result.new(total: 2, successful: 1, results: rows),
                                                botasaurus_configured: true)

        expect(outcome.payload[:results].map { |row| row[:next_step] }).to eq(%w[capture stop])
        expect(outcome.guidance).to include('1 of 2 URLs failed')
      end

      it 'asks for the runtime when a JS shell row has no Botasaurus to retry with' do
        row = { requested_url: 'https://example.com/a', status: 200, articles_count: 0, html_response: true,
                likely_js_shell: true }
        outcome = described_class.batch_inspect(batch_result.new(total: 1, successful: 1, results: [row]),
                                                botasaurus_configured: false)

        expect(outcome.payload[:results].first[:next_step]).to eq('read_runtime')
      end

      it 'gives a failed row the error fields and the step a raising single inspect gives', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one row
        outcome = described_class.batch_inspect(
          batch_result.new(total: 2, successful: 1, results: rows, errors: [nil, timed_out]),
          botasaurus_configured: true
        )

        expect(outcome.payload[:results].first[:next_step]).to eq('capture')
        expect(outcome.payload[:results].last).to include(class: 'Html2rss::RequestService::RequestTimedOut',
                                                          message: 'slow', next_step: 'stop')
      end

      it 'keeps the inspect step when no URL succeeded' do
        outcome = described_class.batch_inspect(batch_result.new(total: 2, successful: 0, results: rows),
                                                botasaurus_configured: true)

        expect(outcome.next_step.name).to eq(:inspect)
      end
    end

    describe '.batch_recon' do
      let(:rows) do
        [{ requested_url: 'https://example.com/a', verdict: :build },
         { requested_url: 'https://example.com/b', verdict: :drop }]
      end

      it 'gives each row the next_step a single recon would give', :aggregate_failures do
        outcome = described_class.batch_recon(batch_result.new(total: 2, successful: 1, results: rows))

        expect(outcome.payload[:results].map { |row| row[:next_step] }).to eq(%w[capture scrape])
        expect(outcome.next_step.name).to eq(:done)
      end

      it 'gives a failed row the error fields and the step a raising single recon gives', :aggregate_failures do
        outcome = described_class.batch_recon(
          batch_result.new(total: 2, successful: 1, results: rows, errors: [nil, timed_out])
        )

        expect(outcome.payload[:results].map { |row| row[:next_step] }).to eq(%w[capture inspect])
        expect(outcome.payload[:results].last).to include(class: 'Html2rss::RequestService::RequestTimedOut')
      end

      it 'keeps the recon step when no URL succeeded' do
        outcome = described_class.batch_recon(batch_result.new(total: 2, successful: 0, results: rows))

        expect(outcome.next_step.name).to eq(:recon)
      end
    end
  end

  describe 'test guidance' do
    let(:warned) do
      Html2rss::Curation::Test::QualityReport.new(warnings: %w[thin_titles dup_urls],
                                                  metrics: { item_count: 6, dated_count: 6, thin_title_count: 0,
                                                             median_title_length: 40 },
                                                  native_feed: nil,
                                                  defer_reason: nil)
    end

    it 'uses the apply guidance on success without warnings' do
      outcome = described_class.test(test_result(success: true))

      expect(outcome.guidance).to eq(described_class::NextStep[:apply].guidance)
    end

    it 'appends quality warnings to the apply guidance on success', :aggregate_failures do
      outcome = described_class.test(test_result(success: true, quality_report: warned))

      expect(outcome.guidance).to eq(
        "#{described_class::NextStep[:apply].guidance} Review payload.quality_report warnings: thin_titles, dup_urls."
      )
      expect(outcome.payload[:quality_report]).to include(warnings: %w[thin_titles dup_urls])
    end

    context 'when a passing test dropped more matches than it kept' do
      let(:report) do
        Html2rss::Curation::Test::QualityReport.new(
          warnings: [:dropped_without_url], metrics: { item_count: 2, dated_count: 2, dropped_without_url: 3 },
          native_feed: nil, defer_reason: nil
        )
      end

      it 'routes to validate, not apply', :aggregate_failures do
        outcome = described_class.test(test_result(success: true, quality_report: report))

        expect(outcome.next_step.name).to eq(:validate)
        expect(outcome.guidance).to include(described_class::Playbook::REASONS.fetch(:mostly_dropped_without_url))
      end

      it 'still applies when drops equal the kept items' do
        even = report.amend([], { dropped_without_url: 2 })

        expect(described_class.test(test_result(success: true, quality_report: even)).next_step.name).to eq(:apply)
      end
    end

    it 'points a min_items failure at the url selector when items lack a URL' do # rubocop:disable RSpec/ExampleLength
      report = Html2rss::Curation::Test::QualityReport.new(
        warnings: [:dropped_without_url], native_feed: nil, defer_reason: nil,
        metrics: { item_count: 0, dated_count: 0, dropped_without_url: 2 }
      )
      outcome = described_class.test(test_result(error_message: 'Extracted 0 items (minimum required: 1)',
                                                 quality_report: report))

      expect(outcome.guidance).to eq(
        'Extracted 0 items (minimum required: 1) ' \
        "#{described_class::Playbook.guidance(described_class::NextStep[:validate], :test_failed)} " \
        'Review payload.quality_report warnings: dropped_without_url. ' \
        'Selector matches dropped for having no URL: 2. Narrow selectors.items to the article nodes ' \
        'or fix the selectors.url selector (it must match a link on each item).'
      )
    end

    context 'when exclusion left no items' do
      let(:report) do
        Html2rss::Curation::Test::QualityReport.new(
          warnings: [], metrics: { item_count: 0, dated_count: 0,
                                   excluded_items: 3 }, native_feed: nil, defer_reason: nil
        )
      end

      it 'names the excluded_items metrics in the guidance', :aggregate_failures do
        guidance = described_class.test(test_result(error_message: 'Extracted 0 items',
                                                    quality_report: report)).guidance

        expect(guidance).to end_with('relax selectors.items.exclude or filters.exclude.')
        expect(guidance).to include('Every item was excluded: check payload.quality_report metrics.excluded_items')
        expect(guidance).not_to include('warnings:')
      end
    end

    it 'leads with the test error message on failure' do
      outcome = described_class.test(test_result(error_message: 'Feed is empty'))

      expect(outcome.guidance).to start_with('Feed is empty ')
    end

    it 'falls back to the next_step guidance when the failure carries no message' do
      outcome = described_class.test(test_result.with(error_message: nil))

      expect(outcome.guidance).to eq(
        described_class::Playbook.guidance(described_class::NextStep[:validate], :test_failed)
      )
    end
  end

  describe '.validate' do
    it 'points at test with an empty payload on schema success', :aggregate_failures do
      outcome = described_class.validate(report: Html2rss::Config::ValidationReport.ok)

      expect(outcome.ok).to be(true)
      expect(outcome.next_step.name).to eq(:test)
      expect(outcome.payload).to eq({})
    end

    # rubocop:disable-next RSpec/ExampleLength
    it 'stays on validate when schema issues are present', :aggregate_failures do
      issue = Html2rss::Config::ValidationIssue.new(
        path: %i[channel], code: :missing_key, message: 'is missing'
      )
      report = Html2rss::Config::ValidationReport.failure([issue])
      outcome = described_class.validate(report:)

      expect(outcome.ok).to be(false)
      expect(outcome.next_step.name).to eq(:validate)
      expect(outcome.payload).to eq(issues: [issue.to_h])
    end
  end

  describe '.test' do
    let(:outline) { [{ selector: 'div.entry-header', count: 4, sample: 'Post 1', href: '/blog/post-1' }] }

    let(:min_items) { Html2rss::Curation::Test::FailureKind[:min_items] }

    it 'carries dom_outline and names it in guidance', :aggregate_failures do
      result = described_class.test(test_result(failure_kind: min_items, dom_outline: outline))

      expect(result.payload[:dom_outline]).to eq(outline)
      expect(result.guidance).to include('payload.dom_outline')
    end

    it 'leaves dom_outline out of payload and guidance when the run found none', :aggregate_failures do
      result = described_class.test(test_result(failure_kind: min_items))

      expect(result.payload).not_to have_key(:dom_outline)
      expect(result.guidance).not_to include('dom_outline')
    end

    it 'points at apply on success' do
      expect(described_class.test(test_result(success: true)).next_step.name).to eq(:apply)
    end

    it 'points at validate on schema failure', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      result = test_result(
        failure_kind: Html2rss::Curation::Test::FailureKind[:schema],
        validation_issues: [
          Html2rss::Config::ValidationIssue.new(path: %i[channel], code: :missing_key, message: 'missing')
        ],
        error_message: 'Configuration schema validation failed'
      )
      outcome = described_class.test(result)
      expect(outcome.next_step.name).to eq(:validate)
      expect(outcome.guidance).not_to include(described_class::Playbook::REASONS.fetch(:test_failed))
    end

    it 'treats a NoItemsError subclass as an extraction failure to revise', :aggregate_failures do
      subclass = Class.new(Html2rss::NoItemsError)
      error = subclass.new(attempts: [{ strategy: :default, items_count: 0 }])
      outcome = described_class.test(test_result(error:))

      expect(outcome.next_step.name).to eq(:validate)
      expect(outcome.guidance).to include(described_class::Playbook::REASONS.fetch(:test_failed))
    end

    %i[execution min_items quality].each do |kind|
      it "sends a #{kind} failure to a config revision, not to stop", :aggregate_failures do
        outcome = described_class.test(test_result(failure_kind: Html2rss::Curation::Test::FailureKind[kind]))

        expect(outcome.next_step.name).to eq(:validate)
        expect(outcome.guidance).to include(described_class::Playbook::REASONS.fetch(:test_failed))
        expect(outcome.guidance).not_to include('Stop:')
      end
    end

    context 'when comparing a raised error with the same error on the error path' do
      let(:request_service) { Html2rss::RequestService }
      let(:errors) do
        [request_service::RequestTimedOut.new('x'), request_service::BlockedSurfaceDetected.new('x'),
         request_service::ConnectionFailed.new('x'), request_service::BotasaurusServiceFailed.new('x'),
         request_service::BotasaurusConnectionFailed.new('x'), request_service::BotasaurusNotConfigured.new('x'),
         request_service::DeterministicHttpStatus.new('x', status: 404), request_service::PrivateNetworkDenied.new('x'),
         request_service::UnresolvableHost.new('x'), request_service::UnresolvableHost.new('x', temporary: true),
         request_service::RequestBudgetExceeded.new('x'), request_service::UnknownStrategy.new('x'),
         request_service::UnsupportedUrlScheme.new('x'), Html2rss::Selectors::InvalidSelectorName.new('x'),
         Html2rss::MCP::Server::HttpTransportUnavailable.new('x')]
      end

      it 'routes test and from_error to the same step', :aggregate_failures do
        errors.each do |error|
          result = test_result(failure_kind: Html2rss::Curation::Test::FailureKind[:execution], error:)

          expect(described_class.test(result).next_step.name)
            .to eq(described_class.from_error(error).next_step.name), error.class.name
        end
      end

      it 'stops on a missing host name but not on a lookup that may succeed later', :aggregate_failures do
        missing = Html2rss::RequestService::UnresolvableHost.new('x')
        temporary = Html2rss::RequestService::UnresolvableHost.new('x', temporary: true)

        expect(described_class.from_error(missing).next_step.name).to eq(:stop)
        expect(described_class.from_error(temporary).next_step.name).to eq(:inspect)
      end

      it 'keeps an empty extraction a config revision, not an inspect' do
        error = Html2rss::NoItemsError.new(attempts: [{ strategy: :default, items_count: 0 }])
        result = test_result(failure_kind: Html2rss::Curation::Test::FailureKind[:execution], error:)

        expect(described_class.test(result).next_step.name).to eq(:validate)
      end
    end

    context 'when the execution failure is a failed fetch' do
      let(:request_service) { Html2rss::RequestService }
      let(:execution) { Html2rss::Curation::Test::FailureKind[:execution] }

      {
        'a timeout' => %i[RequestTimedOut inspect],
        'a blocked surface' => %i[BlockedSurfaceDetected inspect],
        'a refused connection' => %i[ConnectionFailed inspect],
        'a Botasaurus service error' => %i[BotasaurusServiceFailed inspect],
        'a deterministic HTTP status' => %i[DeterministicHttpStatus stop]
      }.each do |label, (error_class, step)|
        it "routes #{label} as the error alone would, not as a bad config", :aggregate_failures do
          error = request_service.const_get(error_class).new('failed')
          outcome = described_class.test(test_result(failure_kind: execution, error_message: 'failed', error:))

          expect(outcome.next_step.name).to eq(step)
          expect(outcome.guidance).not_to include(described_class::Playbook::REASONS.fetch(:test_failed))
        end
      end

      it 'explains that the fetch failed, not the config', :aggregate_failures do
        error = request_service::RequestTimedOut.new('slow')
        outcome = described_class.test(test_result(failure_kind: execution, error:))

        expect(outcome.guidance).to include(described_class::Playbook::REASONS.fetch(:transport_failed))
        expect(outcome.guidance).to include('payload.error_kind')
      end

      it 'repairs a config error raised during execution as the error path does', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one envelope
        error = Html2rss::Selectors::InvalidSelectorName.new('bad name')
        outcome = described_class.test(test_result(failure_kind: execution, error_message: 'bad name', error:))

        expect(outcome.guidance).to start_with('bad name Call validate with yaml or a config hash')
        expect(outcome.guidance).to include('payload.error_message names the offending key or value',
                                            described_class::Playbook::REVISION_CAP)
        expect(outcome.guidance).not_to include('payload.message', described_class::Playbook::REASONS.fetch(:test_failed))
      end

      it 'tells an exhausted request budget to raise max_requests', :aggregate_failures do
        error = request_service::RequestBudgetExceeded.new('budget')
        outcome = described_class.test(test_result(failure_kind: execution, error:))

        expect(outcome.next_step.name).to eq(:validate)
        expect(outcome.guidance).to include(described_class::Playbook::ERROR_BUDGET_GUIDANCE)
      end

      it 'never names payload.retry_url, which a test payload does not carry' do
        error = request_service::UnsupportedUrlScheme.new('downgraded', retry_url: 'https://example.com/a')

        expect(described_class.test(test_result(failure_kind: execution, error:)).guidance)
          .not_to include('retry_url')
      end
    end

    context 'when the execution failure is an unreachable Botasaurus service' do
      let(:outcome) do
        error = Html2rss::RequestService::BotasaurusConnectionFailed.new('connection refused (host:1234)')
        described_class.test(test_result(failure_kind: Html2rss::Curation::Test::FailureKind[:execution],
                                         error_message: error.message, error:))
      end

      it 'points at the runtime with the service guidance and never leaks the message', :aggregate_failures do
        expect(outcome.next_step.name).to eq(:read_runtime)
        expect(outcome.guidance).to eq(described_class::Playbook::SCRAPER_UNAVAILABLE_GUIDANCE)
      end
    end
  end

  describe '.apply' do
    it 'tells a saved apply where the bundle is', :aggregate_failures do
      saved = { id: 'a', path: 'configs/a.yml' }
      outcome = described_class.apply(rss: '<rss/>', item_count: 1, saved:)

      expect(outcome.guidance).to eq(described_class::Playbook::SAVED_GUIDANCE)
      expect(outcome.payload[:saved]).to eq(saved)
    end

    it 'keeps the stop guidance for an empty feed even when a saved hash is passed' do
      expect(described_class.apply(rss: '<rss/>', item_count: 0, saved: { id: 'a' }).guidance)
        .not_to eq(described_class::Playbook::SAVED_GUIDANCE)
    end

    it 'points at done when RSS items exist', :aggregate_failures do
      outcome = described_class.apply(rss: '<rss/>', item_count: 1)

      expect(outcome.ok).to be(true)
      expect(outcome.next_step.name).to eq(:done)
      expect(outcome.guidance).to eq(described_class::NextStep[:done].guidance)
      expect(outcome.payload).to eq(rss: '<rss/>', item_count: 1)
    end

    it 'is not ok and asks for a config revision when item_count is zero' do
      outcome = described_class.apply(rss: '<rss/>', item_count: 0)

      expect(outcome).to have_attributes(
        ok: false, next_step: have_attributes(name: :validate),
        guidance: described_class::Playbook.guidance(described_class::NextStep[:validate], :apply_empty)
      )
    end

    it 'is not ok when the ship gate reports empty even with items', :aggregate_failures do
      outcome = described_class.apply(rss: '<rss/>', item_count: 3, empty: true)

      expect(outcome).to have_attributes(ok: false, next_step: have_attributes(name: :validate))
      expect(outcome.payload).to eq(rss: '<rss/>', item_count: 3)
    end

    it 'includes quality_report in the payload only when given', :aggregate_failures do
      outcome = described_class.apply(rss: '<rss/>', item_count: 1, quality_report: { warnings: [] })

      expect(outcome.payload).to eq(rss: '<rss/>', item_count: 1, quality_report: { warnings: [] })
    end
  end

  describe '#initialize' do
    let(:done) { described_class::NextStep[:done] }

    it 'rejects a next_step that is not a NextStep' do
      expect { described_class.new(ok: true, next_step: :done, guidance: 'g', payload: {}) }
        .to raise_error(described_class::InvalidError, 'next_step must be a NextStep')
    end

    it 'rejects a payload that is not a Hash' do
      expect { described_class.new(ok: true, next_step: done, guidance: 'g', payload: []) }
        .to raise_error(described_class::InvalidError, 'payload must be a Hash')
    end

    it 'coerces ok to a boolean and freezes a copy of the payload', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- envelope invariants
      source = { a: 1 }
      outcome = described_class.new(ok: 'yes', next_step: done, guidance: :hint, payload: source)

      expect(outcome).to have_attributes(ok: true, guidance: 'hint')
      expect(outcome.guidance).to be_frozen
      expect(outcome.payload).to be_frozen
      expect(source).not_to be_frozen
    end
  end

  describe '.from_error' do
    let(:outlined) do
      Html2rss::NoItemsError.new(attempts: [{ strategy: :default, items_count: 0 }],
                                 dom_outline: [{ selector: 'div.entry-header', count: 4 }])
    end

    it 'ends a bundle error in validate with its own fix', :aggregate_failures do
      error = Html2rss::FeedsDirectory::UnknownId.new('No saved feed x.')
      outcome = described_class.from_error(error, tool: 'remove')

      expect(outcome.next_step.name).to eq(:validate)
      expect(outcome.guidance).to start_with('Call `feeds` for the saved ids')
    end

    it 'gives an unset feeds directory on apply the retry-without-save fix and read_runtime', :aggregate_failures do
      error = Html2rss::Curation::LocalFeeds::NotConfigured.new('unset')
      outcome = described_class.from_error(error, tool: 'apply')

      expect(outcome.next_step.name).to eq(:read_runtime)
      expect(outcome.guidance).to eq(described_class::FeedsDirectoryErrors::APPLY_NOT_CONFIGURED)
    end

    it 'carries dom_outline from an empty extraction and names it in guidance', :aggregate_failures do
      result = described_class.from_error(outlined, url: 'https://example.com', tool: 'scrape')

      expect(result.payload[:dom_outline]).to eq([{ selector: 'div.entry-header', count: 4 }])
      expect(result.guidance).to include('payload.dom_outline')
    end

    it 'leaves dom_outline out when the empty page had none', :aggregate_failures do
      plain = Html2rss::NoItemsError.new(attempts: [{ strategy: :default, items_count: 0 }])
      result = described_class.from_error(plain, url: 'https://example.com', tool: 'scrape')

      expect(result.payload).not_to have_key(:dom_outline)
      expect(result.guidance).not_to include('dom_outline')
    end

    context 'when the Botasaurus service is unreachable' do
      let(:message) { 'Connection refused for "scraper.invalid" port 9' }
      let(:auto_chain) do
        [{ strategy: :default, items_count: 0, error_class: nil },
         { strategy: :botasaurus, items_count: nil, error_class: 'Html2rss::RequestService::BotasaurusConnectionFailed',
           error_kind: :scraper_unavailable }]
      end

      # rubocop:disable RSpec/ExampleLength -- one envelope per tool
      %w[capture inspect scrape].each do |tool|
        it "tells #{tool} to start the service and retry the call, never to stop or inspect", :aggregate_failures do
          error = Html2rss::RequestService::BotasaurusConnectionFailed.new(message)
          outcome = described_class.from_error(error, url: 'https://example.com', tool:)

          expect(outcome.next_step.name).to eq(:read_runtime)
          expect(outcome.guidance).to eq(described_class::Playbook::SCRAPER_UNAVAILABLE_GUIDANCE)
          expect(outcome.guidance).to include('BOTASAURUS_SCRAPER_URL', 'retry the same call')
          expect(outcome.guidance).not_to match(/inspect|stop/i)
          expect(outcome.guidance).not_to include('scraper.invalid')
        end
      end

      it 'routes an auto chain whose Botasaurus hop was unreachable the same way', :aggregate_failures do
        error = Html2rss::RequestService::BotasaurusConnectionFailed.new(message)
        error.attempts = auto_chain
        outcome = described_class.from_error(error, url: 'https://example.com', tool: 'scrape')

        expect(outcome.next_step.name).to eq(:read_runtime)
        expect(outcome.payload).to include(kind: :scraper_unavailable)
      end

      it 'does not count the unreachable attempt as Botasaurus having run', :aggregate_failures do
        empty = Html2rss::NoItemsError.new(attempts: auto_chain, surface_category: :app_shell)

        expect(described_class.from_error(empty, tool: 'scrape').next_step.name).to eq(:inspect)
        expect(described_class.from_error(empty, tool: 'scrape').guidance).not_to include('Stop:')
      end

      it 'does not count an unconfigured Botasaurus attempt as a run' do
        unset = Html2rss::NoItemsError.new(
          attempts: [{ strategy: :botasaurus, error_class: 'Html2rss::RequestService::BotasaurusNotConfigured',
                       error_kind: :environment }],
          surface_category: :app_shell
        )

        expect(described_class.from_error(unset, tool: 'scrape').next_step.name).to eq(:inspect)
      end

      it 'still counts a Botasaurus attempt that fetched the page as a run' do
        ran = Html2rss::NoItemsError.new(attempts: [{ strategy: :botasaurus, items_count: 0 }],
                                         surface_category: :app_shell)

        expect(described_class.from_error(ran, tool: 'scrape').next_step.name).to eq(:stop)
      end
      # rubocop:enable RSpec/ExampleLength
    end

    it 'maps BotasaurusNotConfigured to read_runtime without leaking env', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- class/message only
      error = Html2rss::RequestService::BotasaurusNotConfigured.new('BOTASAURUS_SCRAPER_URL is required')
      outcome = described_class.from_error(error)

      expect(outcome.ok).to be(false)
      expect(outcome.next_step.name).to eq(:read_runtime)
      expect(outcome.payload).to eq(
        class: 'Html2rss::RequestService::BotasaurusNotConfigured',
        kind: :environment,
        message: 'BOTASAURUS_SCRAPER_URL is required'
      )
      expect(outcome.payload.keys).to contain_exactly(:class, :kind, :message)
    end

    {
      'an unknown surface after the default strategy' => [nil, [:default], :inspect],
      'an app shell after the default strategy' => [:app_shell, [:default], :inspect],
      'a blocked surface Botasaurus never tried' => [:blocked_surface, [:default], :inspect],
      'an app shell Botasaurus also tried' => [:app_shell, %i[default botasaurus], :stop],
      'an unsupported surface' => [:unsupported_surface, [:default], :stop],
      'a high-entropy surface' => [:high_entropy_surface, [:default], :stop]
    }.each do |label, (surface, strategies, step)|
      it "maps NoItemsError on #{label} to #{step}" do
        error = Html2rss::NoItemsError.new(attempts: strategies.map do |strategy|
          { strategy:, items_count: 0 }
        end,
                                           surface_category: surface)

        expect(described_class.from_error(error).next_step.name).to eq(step)
      end
    end

    it 'never sends the agent back to the tool that just failed', :aggregate_failures do
      error = Html2rss::RequestService::RequestTimedOut.new('slow')

      expect(described_class.from_error(error, tool: 'scrape').next_step.name).to eq(:inspect)
      expect(described_class.from_error(error, tool: 'inspect').next_step.name).to eq(:stop)
    end

    it 'renders config guidance from its parameters' do
      expect(described_class::Playbook.config_guidance(message_key: 'error_message', tool: 'scrape')).to eq(
        'The input is invalid: payload.error_message names the offending key or value. Fix it and call scrape again.'
      )
    end

    it 'lets a failed validate call point at validate again' do
      error = Html2rss::MCP::Contract::InvalidArgumentsError.new('Missing required arguments: yaml')

      expect(described_class.from_error(error, tool: 'validate').guidance).to eq(
        "#{described_class::NextStep[:validate].guidance} The input is invalid: payload.message names the " \
        'offending key or value. Fix it and call the tool again.'
      )
    end

    it 'points a failed Botasaurus configuration at the runtime guidance' do
      error = Html2rss::RequestService::BotasaurusNotConfigured.new('unset')

      expect(described_class.from_error(error).guidance).to eq(described_class::NextStep[:read_runtime].guidance)
    end

    it 'maps ExclusiveInputError to validate' do
      error = Html2rss::MCP::ConfigArgument::ExclusiveInputError.new('Provide exactly one of config or yaml')
      outcome = described_class.from_error(error)

      expect(outcome.next_step.name).to eq(:validate)
    end

    it 'maps UnpublishedRequestError to validate' do
      error = Html2rss::MCP::Contract::UnpublishedRequestError.new('MCP does not accept strategy local_file')
      outcome = described_class.from_error(error)

      expect(outcome.next_step.name).to eq(:validate)
    end

    it 'maps another InvalidOption to validate' do
      outcome = described_class.from_error(Html2rss::InvalidOption.new('Provide exactly one of config or yaml'))

      expect(outcome.next_step.name).to eq(:validate)
    end

    it 'maps InvalidOption from the MCP edge to validate', :aggregate_failures do
      outcome = described_class.from_error(Html2rss::InvalidOption.new('config must be a Hash, got String'))

      expect(outcome.next_step.name).to eq(:validate)
      expect(outcome.payload).to eq(class: 'Html2rss::InvalidOption', kind: :config,
                                    message: 'config must be a Hash, got String')
    end

    it 'maps other exceptions to stop' do
      outcome = described_class.from_error(StandardError.new('boom'))

      expect(outcome.next_step.name).to eq(:stop)
    end

    it 'maps an internal bug class to stop' do
      expect(described_class.from_error(Encoding::CompatibilityError.new('x')).next_step.name).to eq(:stop)
    end

    it 'maps every config-kind error to validate and names the offending input, by kind', :aggregate_failures do
      [Html2rss::Config::InvalidConfig, Html2rss::InvalidUrl, Html2rss::Selectors::InvalidSelectorName].each do |klass|
        outcome = described_class.from_error(klass.new('no'))

        expect(outcome.next_step.name).to eq(:validate)
        expect(outcome.guidance).to include('payload.message names the offending key or value')
      end
    end

    it 'sends a config-kind request rejection to validate', :aggregate_failures do
      [Html2rss::RequestService::UnknownStrategy, Html2rss::RequestService::UnsupportedUrlScheme].each do |klass|
        expect(described_class.from_error(klass.new('no such strategy')).next_step.name).to eq(:validate)
      end
    end

    it 'sends an exhausted request budget to validate with the max_requests hint', :aggregate_failures do
      outcome = described_class.from_error(Html2rss::RequestService::RequestBudgetExceeded.new('x'), tool: 'capture')

      expect(outcome.next_step.name).to eq(:validate)
      expect(outcome.guidance).to include(described_class::Playbook::ERROR_BUDGET_GUIDANCE)
    end

    it 'does not open with the config wording for a tool that takes no config', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one envelope per tool
      %w[scrape inspect recon capture].each do |tool|
        guidance = described_class.from_error(Html2rss::InvalidUrl.new('x'), tool:).guidance

        expect(guidance).to start_with('The input is invalid:')
        expect(guidance).to include("call #{tool} again", described_class::Playbook::REVISION_CAP)
        expect(guidance).not_to include('yaml or a config hash')
      end
    end

    it 'keeps the config wording for a tool that takes a config', :aggregate_failures do
      %w[validate test apply].each do |tool|
        guidance = described_class.from_error(Html2rss::InvalidOption.new('x'), tool:).guidance

        expect(guidance).to start_with('Call validate with yaml or a config hash')
        expect(guidance).to include(described_class::Playbook::REVISION_CAP)
      end
    end

    it 'gives a failed batch row the same input guidance as a single scrape or recon call', :aggregate_failures do
      error = Html2rss::InvalidUrl.new('x')
      batch = Html2rss::Curation::Batch::BatchResult.new(total: 1, successful: 0, results: [{ url: 'u' }],
                                                         errors: [error])

      expect(described_class.batch_scrape(batch).payload[:results].first[:next_step]).to eq('validate')
      expect(described_class.batch_recon(batch).payload[:results].first[:next_step]).to eq('validate')
    end

    it 'sends a corrupt feeds manifest to read_runtime with its recovery', :aggregate_failures do
      outcome = described_class.from_error(Html2rss::Registry::InvalidManifest.new('Missing files'), tool: 'feeds')

      expect(outcome.next_step.name).to eq(:read_runtime)
      expect(outcome.guidance).to eq(described_class::FeedsDirectoryErrors::GUIDANCE.fetch(Html2rss::Registry::InvalidManifest))
    end

    it 'maps every environment-kind error to read_runtime' do
      error = Html2rss::MCP::Server::HttpTransportUnavailable.new('no rack')

      expect(described_class.from_error(error).next_step.name).to eq(:read_runtime)
    end

    it 'maps each deterministic rejection that is no config error to stop', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one table
      rejections = Html2rss::FeedPipeline::AutoStrategy::NON_RETRYABLE_ERRORS.reject do |klass|
        klass <= Html2rss::ConfigError || klass <= Html2rss::RequestService::RequestBudgetExceeded
      end

      rejections.each do |klass|
        expect(described_class.from_error(klass.new('no')).next_step.name).to eq(:stop)
      end
    end

    it 'maps a deterministic HTTP status to stop and shows the status', :aggregate_failures do
      error = Html2rss::RequestService::DeterministicHttpStatus.new('HTTP 404', status: 404)
      outcome = described_class.from_error(error)

      expect(outcome.next_step.name).to eq(:stop)
      expect(outcome.payload).to include(status: 404)
    end

    it 'keeps the requested url over the entry url and names the kind', :aggregate_failures do
      entry = Html2rss::Url.from_absolute('https://example.com/landing')
      error = Html2rss::RequestService::DeterministicHttpStatus.new('HTTP 404', status: 404, url: entry)
      payload = described_class.from_error(error, url: 'https://example.com/a').payload

      expect(payload).to include(kind: :upstream_status, url: 'https://example.com/a', entry_url: entry.to_s)
    end

    it 'maps a subclass of a deterministic rejection to stop' do
      subclass = Class.new(Html2rss::RequestService::DeterministicHttpStatus)

      expect(described_class.from_error(subclass.new('no')).next_step.name).to eq(:stop)
    end

    it 'keeps transient transport errors on inspect', :aggregate_failures do
      Html2rss::FeedPipeline::AutoStrategy::TERMINAL_TRANSPORT_ERRORS.each do |klass|
        expect(described_class.from_error(klass.new('later')).next_step.name).to eq(:inspect)
      end
    end

    it 'adds the input url to the payload when given', :aggregate_failures do
      outcome = described_class.from_error(StandardError.new('boom'), url: 'https://example.com/a')

      expect(outcome.payload).to eq(class: 'StandardError', message: 'boom', url: 'https://example.com/a')
      expect(described_class.from_error(StandardError.new('boom')).payload).not_to have_key(:url)
    end

    it 'merges the diagnostics an Html2rss::Error carries', :aggregate_failures do
      error = Html2rss::RequestService::RequestTimedOut.new('slow')
      error.transport_meta = { 'request_id' => 'r1' }
      outcome = described_class.from_error(error, url: 'https://example.com')

      expect(outcome.payload).to include(request_id: 'r1', url: 'https://example.com')
    end

    it 'does not promise final_url or status in inspect error guidance', :aggregate_failures do
      outcome = described_class.from_error(Html2rss::RequestService::RequestTimedOut.new('slow'))

      expect(outcome.guidance).to eq(Html2rss::MCP::Outcome::Playbook::ERROR_INSPECT_GUIDANCE)
      expect(outcome.guidance).not_to match(/final_url|status/)
    end

    context 'when every attempted strategy timed out' do
      let(:timeout) { Html2rss::RequestService::RequestTimedOut }
      let(:error) do
        timeout.new('slow').tap do |error|
          error.attempts = [{ error_class: timeout.name, error_kind: :timeout }] * 2
        end
      end

      it 'says a retry is unlikely to help' do
        expect(described_class.from_error(error).guidance).to eq(described_class::Playbook::ERROR_TIMEOUT_GUIDANCE)
      end
    end

    context 'when a timeout subclass carries only timed-out attempts' do
      let(:error) do
        Class.new(Html2rss::RequestService::RequestTimedOut).new('slow').tap { _1.attempts = [{ error_kind: :timeout }] }
      end

      it 'says a retry is unlikely to help' do
        expect(described_class.from_error(error).guidance).to eq(described_class::Playbook::ERROR_TIMEOUT_GUIDANCE)
      end
    end

    context 'when a connection failure carries only timed-out attempts' do
      let(:error) do
        Html2rss::RequestService::ConnectionFailed.new('reset').tap { _1.attempts = [{ error_kind: :timeout }] }
      end

      it 'keeps the retry guidance' do
        expect(described_class.from_error(error).guidance).to eq(described_class::Playbook::ERROR_INSPECT_GUIDANCE)
      end
    end

    context 'when another strategy failed differently before the timeout' do
      let(:timeout) { Html2rss::RequestService::RequestTimedOut }
      let(:error) do
        kinds = %i[connection timeout]
        timeout.new('slow').tap { |error| error.attempts = kinds.map { |kind| { error_kind: kind } } }
      end

      it 'keeps the retry guidance' do
        expect(described_class.from_error(error).guidance).to eq(described_class::Playbook::ERROR_INSPECT_GUIDANCE)
      end
    end

    context 'with a redirect downgraded from https to http' do
      let(:error) do
        Html2rss::RequestService::UnsupportedUrlScheme.new('downgraded', retry_url: 'https://example.com/a')
      end

      it 'carries the https target and points guidance at it', :aggregate_failures do
        outcome = described_class.from_error(error, url: 'https://example.com/')

        expect(outcome.payload).to include(retry_url: 'https://example.com/a')
        expect(outcome.next_step.name).to eq(:validate)
        expect(outcome.guidance).to include('payload.retry_url')
      end

      it 'omits the retry hint without a target' do
        outcome = described_class.from_error(Html2rss::RequestService::UnsupportedUrlScheme.new('x'))

        expect(outcome.guidance).not_to include('retry_url')
      end
    end

    it 'tells the agent not to inspect on stop', :aggregate_failures do
      outcome = described_class.from_error(StandardError.new('boom'))

      expect(outcome.guidance).to eq("#{described_class::NextStep[:stop].guidance} #{described_class::Playbook::ERROR_STOP_GUIDANCE}")
      expect(outcome.guidance).to include('Do not call inspect')
    end
  end

  describe '#to_h' do
    it 'serializes next_step as a wire string and keeps payload', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- wire shape
      outcome = described_class.apply(rss: '<rss/>', item_count: 2)
      wire = outcome.to_h

      expect(wire).to eq(
        ok: true,
        next_step: 'done',
        guidance: outcome.guidance,
        payload: { rss: '<rss/>', item_count: 2 }
      )
      expect(wire[:next_step]).to be_a(String)
    end
  end
end
