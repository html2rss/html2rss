# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'mcp'
require 'climate_control'
require 'rss'
require 'tmpdir'

RSpec.describe Html2rss::MCP::Server do
  subject(:protocol_server) { described_class.build }

  let(:valid_config) do
    {
      channel: { url: 'https://example.com', title: 'Example', time_zone: 'UTC' },
      selectors: {
        items: { selector: 'div.item', enhance: false },
        title: { selector: 'h2' },
        url: { selector: 'a', extractor: 'href' }
      }
    }
  end

  let(:call_tool) do
    lambda do |name, arguments|
      payload = {
        jsonrpc: '2.0',
        id: 1,
        method: 'tools/call',
        params: { name:, arguments: }
      }
      JSON.parse(protocol_server.handle_json(JSON.generate(payload)), symbolize_names: true)
    end
  end

  let(:read_resource) do
    lambda do |uri|
      payload = {
        jsonrpc: '2.0',
        id: 2,
        method: 'resources/read',
        params: { uri: }
      }
      JSON.parse(protocol_server.handle_json(JSON.generate(payload)), symbolize_names: true)
    end
  end

  let(:get_prompt) do
    lambda do |name, arguments|
      payload = {
        jsonrpc: '2.0',
        id: 3,
        method: 'prompts/get',
        params: { name:, arguments: }
      }
      JSON.parse(protocol_server.handle_json(JSON.generate(payload)), symbolize_names: true)
    end
  end

  describe '.build' do
    # rubocop:disable-next RSpec/ExampleLength -- registration contract is one assertion story
    it 'registers tools, resources, prompts, and decision-tree instructions', :aggregate_failures do
      expect(protocol_server.title).to eq('html2rss')
      expect(protocol_server.configuration.validate_tool_call_results?).to be(true)
      expect(protocol_server.tools.keys).to contain_exactly(
        'scrape', 'inspect', 'recon', 'batch_scrape', 'batch_inspect', 'batch_recon',
        'capture', 'validate', 'test', 'apply', 'feeds', 'remove'
      )
      expect(protocol_server.tools.keys).to match_array(
        Html2rss::MCP::Server::Tools::TOOLS.map(&:name)
      )
      expect(protocol_server.prompts.keys).to contain_exactly('scrape-webpage', 'capture-feed-config')
      expect(protocol_server.instructions).to include('default (HTTPX) → Botasaurus auto strategy')
      expect(protocol_server.instructions).to include('html2rss://runtime', 'catalog_fingerprint')
      expect(protocol_server.instructions).to include('so keep enhance true')
      expect(protocol_server.instructions).to include('payload.item_count')
      expect(protocol_server.instructions).to include('test')
      expect(protocol_server.instructions).not_to include('_meta')
      expect(protocol_server.instructions).not_to include('try explicit "default"')
      expect(protocol_server.tools['validate'].description).to include('html2rss://schema')
      expect(protocol_server.tools['capture'].description).to include('html2rss://schema')
      scrape_schema = protocol_server.tools['scrape'].input_schema.to_h
      inspect_schema = protocol_server.tools['inspect'].input_schema.to_h
      expect(scrape_schema.dig(:properties, :strategy, :description)).to include('fallback chain')
      expect(inspect_schema.dig(:properties, :strategy, :description)).to include('default')
    end
  end

  describe 'tools/call contracts' do
    describe 'scrape' do
      before do
        status = Html2rss::Status.build(articles: [], dedup_dropped: 0, admission_drops: { 'credit' => 1 })
        feed_result = instance_double(
          Html2rss::FeedResult,
          to_json_feed: { title: 'Channel', items: [{ title: 'A', url: 'https://example.com/a' }] },
          status:
        )
        allow(Html2rss).to receive(:scrape).and_return(feed_result)
      end

      # rubocop:disable-next RSpec/ExampleLength -- tools/call envelope contract
      it 'returns an envelope with items in payload and no _meta', :aggregate_failures do
        result = call_tool.call('scrape', { url: 'https://example.com', strategy: 'auto' })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(Html2rss).to have_received(:scrape).with(
          'https://example.com',
          hash_including(strategy: :auto)
        )
        expect(result.dig(:result, :isError)).to be(false)
        expect(result.dig(:result, :_meta)).to be_nil
        expect(result.dig(:result, :structuredContent)).to eq(envelope)
        expect(envelope).to include(ok: true, next_step: 'done')
        expect(envelope[:payload]).to include(
          total: 1,
          requested_strategy: 'auto',
          channel_title: 'Channel',
          items: [{ title: 'A', url: 'https://example.com/a' }],
          admission_drops: { credit: 1 }
        )
      end

      %w[scrape inspect recon capture batch_scrape batch_inspect batch_recon].each do |tool|
        it "answers a #{tool} call without its required argument with the validate envelope", :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- tools/call envelope contract
          result = call_tool.call(tool, {})
          envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

          expect(result.dig(:result, :isError)).to be(true)
          expect(result.dig(:result, :structuredContent)).to eq(envelope)
          expect(envelope).to include(ok: false, next_step: 'validate')
          expect(envelope[:payload]).to include(class: 'Html2rss::MCP::Contract::InvalidArgumentsError',
                                                message: start_with('Missing required arguments'))
        end
      end

      {
        'no arguments' => {},
        'both config and yaml' => { config: { channel: {} }, yaml: 'channel: {}' }
      }.each do |label, arguments|
        it "answers an apply call with #{label} with the validate envelope", :aggregate_failures do
          result = call_tool.call('apply', arguments)
          envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

          expect(result.dig(:result, :isError)).to be(true)
          expect(envelope).to include(ok: false, next_step: 'validate')
          expect(envelope[:payload]).to include(message: include('exactly one of config or yaml'))
        end
      end

      it 'answers an apply call with neither url nor channel.url with the validate envelope', :aggregate_failures do
        result = call_tool.call('apply', { config: { channel: { title: 'No URL' } } })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(result.dig(:result, :isError)).to be(true)
        expect(envelope).to include(ok: false, next_step: 'validate')
        expect(envelope[:payload][:message]).to include('channel.url')
      end

      it 'answers an argument that breaks the input schema with the validate envelope', :aggregate_failures do
        result = call_tool.call('scrape', { url: 'https://example.com', limit: 'many' })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(result.dig(:result, :isError)).to be(true)
        expect(envelope).to include(ok: false, next_step: 'validate')
        expect(envelope[:payload][:message]).to start_with('Invalid arguments')
      end

      it 'does not mark an empty scrape as isError (articles-now is not a ship gate)' do # rubocop:disable RSpec/ExampleLength
        feed_result = instance_double(
          Html2rss::FeedResult,
          to_json_feed: { title: 'Channel', items: [] },
          status: Html2rss::Status.build(articles: [], dedup_dropped: 0, admission_drops: {})
        )
        allow(Html2rss).to receive(:scrape).and_return(feed_result)

        result = call_tool.call('scrape', { url: 'https://example.com' })

        expect(result.dig(:result, :isError)).to be(false)
      end

      it 'points an empty scrape at inspect when Botasaurus is unset', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- tools/call next_step contract
        feed_result = instance_double(
          Html2rss::FeedResult,
          to_json_feed: { title: 'Channel', items: [] },
          status: Html2rss::Status.build(articles: [], dedup_dropped: 0, admission_drops: {})
        )
        allow(Html2rss).to receive(:scrape).and_return(feed_result)

        ClimateControl.modify(BOTASAURUS_SCRAPER_URL: nil) do
          result = call_tool.call('scrape', { url: 'https://example.com' })
          envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

          expect(result.dig(:result, :isError)).to be(false)
          expect(envelope[:next_step]).to eq('inspect')
        end
      end
    end

    describe 'batch_scrape' do
      let(:batch_result) do
        Html2rss::Curation::Batch::BatchResult.new(
          total: 2,
          successful: 1,
          results: [
            { url: 'https://example.com/a', ok: true, items_count: 1, items: [{ title: 'A' }], channel_title: 'A' },
            { url: 'https://example.com/b', ok: false, error: 'Boom' }
          ]
        )
      end

      before do
        allow(Html2rss::Curation::Batch).to receive(:batch_scrape).and_return(batch_result)
      end

      # rubocop:disable-next RSpec/ExampleLength
      it 'returns a batch scrape envelope', :aggregate_failures do
        result = call_tool.call('batch_scrape', { urls: ['https://example.com/a', 'https://example.com/b'] })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(Html2rss::Curation::Batch).to have_received(:batch_scrape).with(
          urls: ['https://example.com/a', 'https://example.com/b'],
          strategy: :auto,
          limit: 10,
          concurrency: 5,
          resolution_scope: nil
        )
        expect(result.dig(:result, :isError)).to be(false)
        expect(envelope).to include(ok: true, next_step: 'done')
        expect(envelope[:payload]).to include(total: 2, successful: 1)
      end
    end

    describe 'batch_inspect' do
      let(:batch_result) do
        Html2rss::Curation::Batch::BatchResult.new(
          total: 2,
          successful: 2,
          results: [
            { url: 'https://example.com/a', ok: true, status_code: 200, final_url: 'https://example.com/a' },
            { url: 'https://example.com/b', ok: true, status_code: 200, final_url: 'https://example.com/b' }
          ]
        )
      end

      before do
        allow(Html2rss::Curation::Batch).to receive(:batch_inspect).and_return(batch_result)
      end

      # rubocop:disable-next RSpec/ExampleLength
      it 'returns a batch inspect envelope', :aggregate_failures do
        result = call_tool.call('batch_inspect', { urls: ['https://example.com/a', 'https://example.com/b'] })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(Html2rss::Curation::Batch).to have_received(:batch_inspect).with(
          urls: ['https://example.com/a', 'https://example.com/b'],
          strategy: :auto,
          concurrency: 5
        )
        expect(result.dig(:result, :isError)).to be(false)
        expect(envelope).to include(ok: true, next_step: 'done')
        expect(envelope[:payload]).to include(total: 2, successful: 2)
      end
    end

    describe 'capture' do
      let(:capture_result) do
        Html2rss::Curation::Capture::CaptureResult.new(
          config: valid_config,
          articles_count: 3,
          channel_title: 'Example',
          has_selectors: true,
          segment_strategy: :list,
          admission_drops: {},
          selected_strategy: nil
        )
      end

      before do
        allow(Html2rss::Curation::Capture).to receive(:build).and_return(capture_result)
      end

      # rubocop:disable-next RSpec/ExampleLength -- tools/call envelope contract
      it 'returns CaptureResult.yaml (with modeline) inside payload without _meta', :aggregate_failures do
        result = call_tool.call('capture', { url: 'https://example.com' })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(Html2rss::Curation::Capture).to have_received(:build).with(
          'https://example.com',
          hash_including(strategy: :auto)
        )
        expect(result.dig(:result, :isError)).to be(false)
        expect(result.dig(:result, :_meta)).to be_nil
        expect(envelope).to include(ok: true, next_step: 'test')
        expect(envelope[:payload]).to include(
          yaml: capture_result.yaml,
          articles_count: 3,
          channel_title: 'Example',
          has_selectors: true,
          requested_strategy: 'auto'
        )
        expect(envelope.dig(:payload, :yaml)).to include('yaml-language-server')
      end

      it 'forwards id and directory to the capture', :aggregate_failures do
        call_tool.call('capture', { url: 'https://example.com', id: 'example.com/news-en', directory: true })

        expect(Html2rss::Curation::Capture).to have_received(:build)
          .with('https://example.com', strategy: :auto, id: 'example.com/news-en', directory: true)
      end

      it 'keeps local_file_path out of the schema and drops it when passed', :aggregate_failures do
        call_tool.call('capture', { url: 'https://example.com', local_file_path: '/etc/passwd' })

        expect(Html2rss::MCP::Contract::CAPTURE_INPUT_SCHEMA[:properties]).not_to have_key(:local_file_path)
        expect(Html2rss::Curation::Capture).to have_received(:build).with('https://example.com', strategy: :auto)
      end
    end

    describe 'test' do
      it 'returns apply next_step on successful tools/call', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- tools/call next_step contract
        allow(Html2rss).to receive(:test).and_return(test_result(success: true))

        result = call_tool.call('test', { config: valid_config, min_items: 1, strategy: 'auto' })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(Html2rss).to have_received(:test).with(
          valid_config,
          hash_including(min_items: 1, strategy: :auto, strict_quality: false, compare_enhance: false)
        )
        expect(result.dig(:result, :isError)).to be(false)
        expect(envelope).to include(ok: true, next_step: 'apply')
        expect(envelope[:payload]).to include(item_count: 2, channel_title: 'Example')
      end

      it 'includes quality_report in payload when present', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        quality_report = Html2rss::Curation::Test::QualityReport.new(
          warnings: [:duplicate_urls],
          metrics: { item_count: 2, unique_url_count: 1, junk_title_count: 0, short_title_count: 0,
                     low_word_count: 0 },
          native_feed: nil,
          defer_reason: nil
        )
        allow(Html2rss).to receive(:test).and_return(test_result(success: true, quality_report:))

        result = call_tool.call('test', { config: valid_config, min_items: 1 })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(envelope[:payload][:quality_report]).to include(
          warnings: ['duplicate_urls'],
          metrics: hash_including(item_count: 2, unique_url_count: 1)
        )
        expect(envelope[:guidance]).to include('quality_report warnings: duplicate_urls')
      end

      it 'forwards strict_quality to Html2rss.test', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        allow(Html2rss).to receive(:test).and_return(test_result(success: true))

        call_tool.call('test', { config: valid_config, min_items: 1, strict_quality: true })

        expect(Html2rss).to have_received(:test).with(
          valid_config,
          hash_including(min_items: 1, strict_quality: true, compare_enhance: false)
        )
      end

      it 'forwards compare_enhance to Html2rss.test', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        allow(Html2rss).to receive(:test).and_return(test_result(success: true))

        call_tool.call('test', { config: valid_config, min_items: 1, compare_enhance: true })

        expect(Html2rss).to have_received(:test).with(
          valid_config,
          hash_including(min_items: 1, compare_enhance: true)
        )
      end

      it 'includes enhance_gains in quality_report when present', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        quality_report = Html2rss::Curation::Test::QualityReport.new(
          warnings: [],
          metrics: {
            item_count: 2,
            unique_url_count: 2,
            junk_title_count: 0,
            short_title_count: 0,
            low_word_count: 0,
            enhance_gains: {
              items_probed: 2,
              keys_added: { description: 2 },
              descriptions_added: 2,
              no_op: false
            }
          },
          native_feed: nil,
          defer_reason: nil
        )
        allow(Html2rss).to receive(:test).and_return(test_result(success: true, quality_report:))

        result = call_tool.call('test', { config: valid_config, min_items: 1 })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(envelope[:payload][:quality_report][:metrics][:enhance_gains]).to include(
          descriptions_added: 2,
          no_op: false
        )
      end

      it 'routes quality failure next_step to validate', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        quality_report = Html2rss::Curation::Test::QualityReport.new(
          warnings: [:duplicate_urls],
          metrics: { item_count: 2, unique_url_count: 1, junk_title_count: 0, short_title_count: 0,
                     low_word_count: 0 },
          native_feed: nil,
          defer_reason: nil
        )
        allow(Html2rss).to receive(:test).and_return(
          test_result(
            success: false,
            failure_kind: Html2rss::Curation::Test::FailureKind[:quality],
            error_message: 'Feed quality check failed (duplicate_urls)',
            quality_report:
          )
        )

        result = call_tool.call('test', { config: valid_config, strict_quality: true })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(result.dig(:result, :isError)).to be(true)
        expect(envelope).to include(ok: false, next_step: 'validate')
        expect(envelope[:payload]).to include(failure_kind: 'quality')
        expect(envelope[:guidance]).to include('quality_report')
      end

      it 'preserves config strategy when MCP omits strategy argument', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        config_with_strategy = valid_config.merge(strategy: :default)
        allow(Html2rss::Curation::Test).to receive(:call).and_return(test_result(success: true))

        call_tool.call('test', { config: config_with_strategy, min_items: 1 })

        expect(Html2rss::Curation::Test).to have_received(:call).with(
          hash_including(strategy: 'default'),
          nil,
          hash_including(min_items: 1, strategy: nil)
        )
      end

      it 'routes schema failure next_step to validate', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- tools/call next_step contract
        allow(Html2rss).to receive(:test).and_return(
          test_result(success: false, failure_kind: Html2rss::Curation::Test::FailureKind[:schema])
        )

        result = call_tool.call('test', { config: { bad: true } })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(result.dig(:result, :isError)).to be(true)
        expect(envelope).to include(ok: false, next_step: 'validate')
        expect(envelope[:payload]).to include(failure_kind: 'schema')
        expect(envelope[:payload][:validation_issues]).to contain_exactly(
          hash_including(path: ['channel'], code: 'missing_key', message: 'is missing')
        )
      end
    end

    describe 'validate' do
      it 'succeeds for a valid config', :aggregate_failures do
        result = call_tool.call('validate', { config: valid_config })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(result.dig(:result, :isError)).to be(false)
        expect(envelope).to include(ok: true, next_step: 'test', payload: {})
      end

      it 'accepts yaml XOR config so catalog files skip JSON re-encoding' do
        result = call_tool.call('validate', { yaml: Html2rss::Config.to_yaml(valid_config) })

        expect(result.dig(:result, :isError)).to be(false)
      end

      {
        'both config and yaml' => { config: :valid, yaml: 'channel: {}' },
        'neither config nor yaml' => {}
      }.each do |label, arguments|
        it "marks #{label} as an isError validate envelope", :aggregate_failures do
          result = call_tool.call('validate', arguments.transform_values { |v| v == :valid ? valid_config : v })
          envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

          expect(result.dig(:result, :isError)).to be(true)
          expect(envelope).to include(ok: false, next_step: 'validate')
          expect(envelope.dig(:payload, :message)).to include('exactly one of config or yaml')
        end
      end

      it 'rejects local_file in the parsed config', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- unpublished-strategy envelope
        result = call_tool.call(
          'validate',
          { config: valid_config.merge(strategy: :local_file, request: { local_file_path: '/etc/passwd' }) }
        )
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(result.dig(:result, :isError)).to be(true)
        expect(envelope).to include(ok: false, next_step: 'validate')
        expect(envelope.dig(:payload, :class)).to eq('Html2rss::MCP::Contract::UnpublishedRequestError')
      end

      %w[validate test].each do |tool|
        it "names selectors.url when #{tool} gets a string where a selector hash belongs", :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one envelope per tool
          yaml = "channel:\n  url: https://example.com\nselectors:\n  items:\n    selector: div\n  url: 'a[href]'\n"
          result = call_tool.call(tool, { yaml: })
          envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

          expect(result.dig(:result, :isError)).to be(true)
          expect(envelope).to include(ok: false, next_step: 'validate')
          expect(envelope.to_s).to include('selectors', 'url', 'must be a hash')
          expect(envelope.to_s).not_to include('ArgumentError')
        end
      end

      it 'marks invalid configs as isError with structured issues', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        result = call_tool.call('validate', { config: { bad: true } })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(result.dig(:result, :isError)).to be(true)
        expect(envelope).to include(ok: false, next_step: 'validate')
        expect(envelope[:payload][:issues]).to be_an(Array)
        expect(envelope[:payload][:issues].first).to include(:path, :code, :message)
      end
    end

    describe 'apply' do # rubocop:disable RSpec/MultipleMemoizedHelpers -- RSS item + feed_result doubles
      let(:rss_items) do
        [
          instance_double(
            RSS::Rss::Channel::Item,
            title: 'Example Article Title',
            link: 'https://example.com/a',
            description: nil,
            pubDate: nil
          )
        ]
      end
      let(:feed_result) do
        status = instance_double(
          Html2rss::Status,
          selected_strategy: :default,
          entry_url: 'https://example.com',
          scrape_url: 'https://example.com'
        )
        instance_double(
          Html2rss::FeedResult,
          empty?: false,
          to_rss: instance_double(RSS::Rss, to_s: '<rss/>', items: rss_items),
          status:
        )
      end

      before do
        outcome = Html2rss::FeedPipeline::PipelineOutcome.new(
          response: Html2rss::RequestService::Response.new(
            url: 'https://example.com',
            headers: { 'content-type' => 'text/html' },
            body: '<html></html>'
          ),
          articles: [],
          dedup_dropped: 0,
          selected_strategy: :default,
          attempt_count: 0,
          strategy_attempts: [],
          admission_drops: {},
          scrape_target: nil,
          entry_resolution: nil, feed_channel: nil
        )
        pipeline = instance_double(Html2rss::FeedPipeline, to_outcome_and_result: [outcome, feed_result])
        allow(Html2rss::FeedPipeline).to receive(:new).and_return(pipeline)
        allow(Html2rss::Syndication::Discovery).to receive(:best_feed_url).and_return(nil)
      end

      # rubocop:disable RSpec/ExampleLength -- channel.url fill + RSS envelope
      it 'returns RSS XML from FeedPipeline', :aggregate_failures do
        result = call_tool.call(
          'apply',
          { url: 'https://example.com', config: valid_config.except(:channel) }
        )
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(Html2rss::FeedPipeline).to have_received(:new).with(
          hash_including(channel: hash_including(url: 'https://example.com'))
        )
        expect(result.dig(:result, :isError)).to be(false)
        expect(result.dig(:result, :_meta)).to be_nil
        expect(envelope).to include(ok: true, next_step: 'done')
        expect(envelope[:payload]).to include(rss: '<rss/>', item_count: 1)
      end

      it 'includes quality_report when apply builds enhance audit', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        enhance_config = valid_config.merge(
          selectors: valid_config[:selectors].merge(items: { selector: 'article.card', enhance: true })
        )
        enhance_feed_result = instance_double(
          Html2rss::FeedResult,
          empty?: false,
          to_rss: instance_double(RSS::Rss, to_s: '<rss/>', items: rss_items),
          status: feed_result.status
        )
        fixture_body = File.read(File.expand_path('../../../fixtures/enhance_audit/rich_card.html', __dir__))
        pipeline_response = Html2rss::RequestService::Response.new(
          url: 'https://example.com',
          headers: { 'content-type' => 'text/html' },
          body: fixture_body
        )
        pipeline_outcome = Html2rss::FeedPipeline::PipelineOutcome.new(
          response: pipeline_response,
          articles: [],
          dedup_dropped: 0,
          selected_strategy: :default,
          attempt_count: 0,
          strategy_attempts: [],
          admission_drops: {},
          scrape_target: nil,
          entry_resolution: nil, feed_channel: nil
        )
        pipeline = instance_double(
          Html2rss::FeedPipeline,
          to_outcome_and_result: [pipeline_outcome, enhance_feed_result]
        )
        allow(Html2rss::FeedPipeline).to receive(:new).and_return(pipeline)
        allow(Html2rss::Syndication::Discovery).to receive(:best_feed_url)

        result = call_tool.call('apply', { url: 'https://example.com', config: enhance_config })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(Html2rss::Syndication::Discovery).not_to have_received(:best_feed_url)
        expect(envelope[:payload][:quality_report][:metrics][:enhance_gains]).to include(
          descriptions_added: be >= 1,
          no_op: false
        )
      end
      # rubocop:enable RSpec/ExampleLength
    end

    describe 'apply unpublished local_file' do
      # rubocop:disable-next RSpec/ExampleLength -- security: isError without File.read
      it 'isError and does not read the local file', :aggregate_failures do
        Dir.mktmpdir do |dir|
          path = File.join(dir, 'secret.html')
          File.write(path, '<html><body><div class="item"><h2>Secret</h2><a href="/a">x</a></div></body></html>')
          read_paths = []
          allow(File).to receive(:read).and_wrap_original do |original, name, *rest, **kwargs|
            read_paths << name.to_s
            original.call(name, *rest, **kwargs)
          end

          result = call_tool.call(
            'apply',
            { url: 'https://example.com',
              config: valid_config.merge(strategy: :local_file, request: { local_file_path: path }) }
          )
          envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

          expect(result.dig(:result, :isError)).to be(true)
          expect(envelope).to include(ok: false, next_step: 'validate')
          expect(envelope.dig(:payload, :class)).to eq('Html2rss::MCP::Contract::UnpublishedRequestError')
          expect(read_paths).not_to include(path)
        end
      end
    end

    describe 'apply ship gate' do
      let(:feed_result) do
        status = instance_double(
          Html2rss::Status,
          selected_strategy: :default,
          entry_url: 'https://example.com',
          scrape_url: 'https://example.com'
        )
        instance_double(
          Html2rss::FeedResult,
          empty?: true,
          to_rss: instance_double(RSS::Rss, to_s: '<rss/>', items: []),
          status:
        )
      end

      before do
        outcome = Html2rss::FeedPipeline::PipelineOutcome.new(
          response: Html2rss::RequestService::Response.new(
            url: 'https://example.com',
            headers: { 'content-type' => 'text/html' },
            body: '<html></html>'
          ),
          articles: [],
          dedup_dropped: 0,
          selected_strategy: :default,
          attempt_count: 0,
          strategy_attempts: [],
          admission_drops: {},
          scrape_target: nil,
          entry_resolution: nil, feed_channel: nil
        )
        pipeline = instance_double(Html2rss::FeedPipeline, to_outcome_and_result: [outcome, feed_result])
        allow(Html2rss::FeedPipeline).to receive(:new).and_return(pipeline)
        allow(Html2rss::Syndication::Discovery).to receive(:best_feed_url).and_return(nil)
      end

      it 'marks apply as isError and reports item_count from rss.items.size', :aggregate_failures do
        result = call_tool.call('apply', { url: 'https://example.com', config: valid_config })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(result.dig(:result, :isError)).to be(true)
        expect(result.dig(:result, :_meta)).to be_nil
        expect(envelope[:payload]).to include(item_count: 0)
      end
    end

    describe 'inspect' do
      before do
        allow(Html2rss::Curation::Inspect).to receive(:call).and_return(
          Html2rss::Curation::Inspect::Report.new(
            data: { requested_url: 'https://example.com', strategy: :default, html_response: true }
          )
        )
      end

      # rubocop:disable-next RSpec/ExampleLength -- tools/call diagnostic envelope
      it 'returns diagnostic JSON from Inspect', :aggregate_failures do
        result = call_tool.call('inspect', { url: 'https://example.com' })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(Html2rss::Curation::Inspect).to have_received(:call).with(
          url: 'https://example.com',
          strategy: :auto,
          deep: false
        )
        expect(result.dig(:result, :isError)).to be(false)
        expect(envelope[:payload]).to include(strategy: 'default')
      end
    end

    describe 'error paths' do
      before do
        allow(Html2rss::Log).to receive(:error)
        allow(Html2rss::Log).to receive(:info)
      end

      it 'marks scrape failures as isError', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- envelope error shape
        allow(Html2rss).to receive(:scrape).and_raise(StandardError, 'scrape boom')
        result = call_tool.call('scrape', { url: 'https://example.com' })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(result.dig(:result, :isError)).to be(true)
        expect(envelope).to include(ok: false, next_step: 'stop')
        expect(envelope[:payload]).to include(class: 'StandardError', message: 'scrape boom')
      end

      it 'puts the input url in the error payload', :aggregate_failures do
        allow(Html2rss).to receive(:scrape).and_raise(Html2rss::RequestService::RequestTimedOut, 'slow')
        result = call_tool.call('scrape', { url: 'https://example.com/a' })
        envelope = JSON.parse(result.dig(:result, :content, 0, :text), symbolize_names: true)

        expect(envelope).to include(next_step: 'inspect')
        expect(envelope[:payload]).to include(url: 'https://example.com/a')
      end

      it 'keeps Botasaurus configuration failure envelope and logs free of the env URL value', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- leak contract
        secret = 'http://127.0.0.1:4010/secret-token'
        allow(Html2rss).to receive(:scrape).and_raise(
          Html2rss::RequestService::BotasaurusNotConfigured,
          'BOTASAURUS_SCRAPER_URL is required for strategy=botasaurus.'
        )

        ClimateControl.modify(BOTASAURUS_SCRAPER_URL: secret) do
          result = call_tool.call('scrape', { url: 'https://example.com', strategy: 'botasaurus' })
          text = result.dig(:result, :content, 0, :text)
          envelope = JSON.parse(text, symbolize_names: true)

          expect(result.dig(:result, :isError)).to be(true)
          expect(envelope[:next_step]).to eq('read_runtime')
          expect(text).not_to include('127.0.0.1')
          expect(text).not_to include('secret-token')
          expect(Html2rss::Log).to have_received(:error).with(
            'mcp error Html2rss::RequestService::BotasaurusNotConfigured: ' \
            'BOTASAURUS_SCRAPER_URL is required for strategy=botasaurus.'
          )
        end
      end

      it 'surfaces a ContractError as a JSON-RPC internal error, not a tool error envelope' do
        allow(Html2rss).to receive(:scrape).and_raise(Html2rss::RequestService::Context::InvalidError, 'bug')

        result = call_tool.call('scrape', { url: 'https://example.com' })
        expect(result).to include(error: include(code: -32_603, message: 'Internal error'))
      end

      it 'logs tool exceptions to the gem logger' do
        allow(Html2rss).to receive(:scrape).and_raise(StandardError, 'scrape boom')

        call_tool.call('scrape', { url: 'https://example.com' })

        expect(Html2rss::Log).to have_received(:error).with('mcp error StandardError: scrape boom')
      end

      it 'marks capture failures as isError' do
        allow(Html2rss::Curation::Capture).to receive(:build).and_raise(StandardError, 'capture boom')
        result = call_tool.call('capture', { url: 'https://example.com' })

        expect(result.dig(:result, :isError)).to be(true)
      end

      it 'marks apply failures as isError' do
        pipeline = instance_double(Html2rss::FeedPipeline)
        allow(pipeline).to receive(:to_outcome_and_result).and_raise(StandardError, 'feed boom')
        allow(Html2rss::FeedPipeline).to receive(:new).and_return(pipeline)
        result = call_tool.call('apply', { url: 'https://example.com', config: valid_config })

        expect(result.dig(:result, :isError)).to be(true)
      end

      it 'marks inspect failures as isError' do
        allow(Html2rss::Curation::Inspect).to receive(:call).and_raise(StandardError, 'inspect boom')
        result = call_tool.call('inspect', { url: 'https://example.com' })

        expect(result.dig(:result, :isError)).to be(true)
      end

      it 'marks validate exceptions as isError' do
        allow(Html2rss::Config).to receive(:validate).and_raise(StandardError, 'validate boom')
        result = call_tool.call('validate', { config: valid_config })

        expect(result.dig(:result, :isError)).to be(true)
      end
    end
  end

  describe 'resources/read' do
    it 'returns schema JSON' do
      result = read_resource.call('html2rss://schema')
      text = result.dig(:result, :contents, 0, :text)

      expect(JSON.parse(text)).to include('type' => 'object')
    end

    it 'lists extractor names without claiming full documentation' do
      result = read_resource.call('html2rss://extractors')
      names = JSON.parse(result.dig(:result, :contents, 0, :text))

      expect(names).to include('text', 'href')
    end

    it 'lists the published MCP strategies without local_file', :aggregate_failures do
      result = read_resource.call('html2rss://strategies')
      names = JSON.parse(result.dig(:result, :contents, 0, :text))

      expect(names).to eq(%w[auto default httpx botasaurus])
      expect(names).not_to include('local_file')
    end

    it 'reports runtime catalog identity without leaking secrets', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      ClimateControl.modify(BOTASAURUS_SCRAPER_URL: 'http://127.0.0.1:4010/secret-token') do
        result = read_resource.call('html2rss://runtime')
        text = result.dig(:result, :contents, 0, :text)
        wire = JSON.parse(text)

        expect(wire).to eq(
          'version' => Html2rss::VERSION,
          'mcp_contract_version' => Html2rss::MCP::Contract::MCP_CONTRACT_VERSION,
          'catalog_fingerprint' => Html2rss::MCP::Contract.catalog_fingerprint,
          'tools' => Html2rss::MCP::Contract.catalog_tools,
          'botasaurus_configured' => true,
          'feeds_directory_configured' => false,
          'private_networks_allowed' => false,
          'response_cache_ttl' => nil
        )
        expect(text).not_to include('127.0.0.1')
        expect(text).not_to include('secret-token')
      end
    end
  end

  describe 'tools/list' do
    it 'publishes title, annotations, and outputSchema on every tool', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- listing contract
      payload = { jsonrpc: '2.0', id: 4, method: 'tools/list', params: {} }
      result = JSON.parse(protocol_server.handle_json(JSON.generate(payload)), symbolize_names: true)
      tools = result.dig(:result, :tools)
      scrape = tools.find { |tool| tool[:name] == 'scrape' }
      validate = tools.find { |tool| tool[:name] == 'validate' }

      expect(tools).to all(include(:title, :annotations, :outputSchema))
      expect(scrape[:annotations]).to include(readOnlyHint: true, destructiveHint: false, openWorldHint: true)
      expect(validate[:annotations]).to include(openWorldHint: false)
      expect(scrape[:outputSchema][:required]).to include('ok', 'next_step', 'guidance', 'payload')
    end
  end

  describe 'prompts' do
    it 'embeds AutoStrategy scrape guidance without an extra hop', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      prompt = protocol_server.prompts['scrape-webpage']
      result = prompt.template({ url: 'https://example.com' }, server_context: nil)
      text = result.to_h.dig(:messages, 0, :content, :text)

      expect(text).to include('One call is enough').and include('Do not retry scrape with explicit default')
      expect(text).to include('next_step').and include('payload.items')
      expect(text).not_to include('_meta')
    end

    it 'embeds catalog rewrite and the enhance default on capture-feed-config', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      prompt = protocol_server.prompts['capture-feed-config']
      result = prompt.template({ url: 'https://example.com' }, server_context: nil)
      text = result.to_h.dig(:messages, 0, :content, :text)

      expect(text).to include('enhance defaults to true').and include('directory: true')
      expect(text).to include('payload.yaml').and include('payload.item_count')
      expect(text).not_to include('_meta')
    end

    it 'serves prompts/get through SDK argument types', :aggregate_failures do
      result = get_prompt.call('scrape-webpage', { url: 'https://example.com' })
      text = result.dig(:result, :messages, 0, :content, :text)

      expect(result).not_to have_key(:error)
      expect(text).to include('https://example.com').and include('next_step')
    end
  end

  describe 'foreground request logging' do
    # rubocop:disable-next RSpec/ExampleLength -- start/done pair is one access-log story
    it 'logs tools/call start and done without leaking arguments', :aggregate_failures do
      allow(Html2rss::Log).to receive(:info)

      call_tool.call('validate', { config: valid_config })

      expect(Html2rss::Log).to have_received(:info).with('mcp start tools/call')
      expect(Html2rss::Log).to have_received(:info).with(
        a_string_matching(%r{\Amcp done tools/call tool=validate \d+\.\d+s\z})
      )
    end
  end

  describe '.start' do
    around do |example|
      previous_logger = Html2rss.logger
      previous_level = Html2rss.defaults.log_level
      example.run
    ensure
      Html2rss.configure do |config|
        config.logger = previous_logger
        config.log_level = previous_level
      end
    end

    before do
      allow(MCP::Server::Transports::StdioTransport).to receive(:new).and_return(
        instance_double(MCP::Server::Transports::StdioTransport, open: nil)
      )
      allow(Html2rss::Log).to receive(:info)
    end

    it 'opens stdio transport by default' do
      described_class.start(transport: :stdio)

      expect(MCP::Server::Transports::StdioTransport).to have_received(:new)
    end

    # rubocop:disable-next RSpec/ExampleLength -- stderr vs stdout split is the protocol contract
    it 'writes the start banner to stderr so stdio JSON-RPC stays on stdout', :aggregate_failures do
      allow(Html2rss::Log).to receive(:info).and_call_original
      banner = "html2rss MCP #{Html2rss::VERSION} starting transport=stdio"

      ClimateControl.modify(LOG_LEVEL: 'info') do
        expect { described_class.start(transport: :stdio) }
          .to output(a_string_including(banner)).to_stderr
          .and output('').to_stdout
      end
    end

    it 'defaults the daemon log level to info when LOG_LEVEL is unset' do
      ClimateControl.modify(LOG_LEVEL: nil) do
        described_class.start(transport: :stdio)

        expect(Html2rss.defaults.log_level).to eq(Logger::INFO)
      end
    end

    it 'honors LOG_LEVEL for the daemon' do
      ClimateControl.modify(LOG_LEVEL: 'error') do
        described_class.start(transport: :stdio)

        expect(Html2rss.defaults.log_level).to eq(Logger::ERROR)
      end
    end

    # rubocop:disable-next RSpec/ExampleLength -- Host/Port bind contract
    it 'binds HTTP to loopback via Rackup WEBrick', :aggregate_failures do
      require 'rackup/handler/webrick'
      allow(Rackup::Handler::WEBrick).to receive(:run)

      described_class.start(transport: :http, port: 9090)

      expect(Rackup::Handler::WEBrick).to have_received(:run).with(
        an_instance_of(MCP::Server::Transports::StreamableHTTPTransport),
        hash_including(Host: '127.0.0.1', Port: 9090)
      )
    end

    it 'rejects unknown transports' do
      expect { described_class.start(transport: :udp) }.to raise_error(Html2rss::InvalidOption, /Unknown transport/)
    end

    # rubocop:disable-next RSpec/ExampleLength -- missing-dependency messaging contract
    it 'raises an actionable HttpTransportUnavailable when HTTP deps are missing', :aggregate_failures do
      allow(described_class).to receive(:require).and_wrap_original do |original, name|
        raise LoadError, 'cannot load such file -- rackup' if name == 'rackup'

        original.call(name)
      end

      expect { described_class.start(transport: :http) }
        .to raise_error(described_class::HttpTransportUnavailable, /requires the rackup and webrick gems/) do |error|
          expect(error).to be_a(Html2rss::Error)
          expect(error.cause).to be_a(LoadError)
        end
    end
  end

  describe 'mcp 1.2 invocation shape' do
    # rubocop:disable-next RSpec/ExampleLength -- documents the SDK breakage we fixed
    it 'rejects the broken positional |args, context| tool signature' do
      broken = MCP::Tool.define(
        name: 'broken',
        description: 'broken',
        input_schema: { type: 'object', properties: { url: { type: 'string' } }, required: ['url'] }
      ) do |args, _server_context|
        args.fetch('url')
      end

      expect { broken.call(url: 'https://example.com') }.to raise_error(ArgumentError)
    end

    it 'accepts keyword args with server_context', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      tool = protocol_server.tools['validate']

      response = tool.call(config: valid_config, server_context: nil)

      expect(response).to be_a(MCP::Tool::Response)
      expect(response.error?).to be(false)
      expect(response.structured_content).to include(ok: true, next_step: 'test')
      expect(response.meta).to be_nil
    end
  end
end
