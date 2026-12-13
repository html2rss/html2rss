# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::FeedPipeline::AutoStrategy do
  describe '::NON_RETRYABLE_ERRORS' do
    it 'includes RequestService::RedirectLimitReached' do
      expect(described_class::NON_RETRYABLE_ERRORS)
        .to include(Html2rss::RequestService::RedirectLimitReached)
    end

    it 'does not abort auto when default strategy reports an unsupported content type' do
      expect(described_class::NON_RETRYABLE_ERRORS)
        .not_to include(Html2rss::RequestService::UnsupportedResponseContentType)
    end
  end

  describe '::TERMINAL_TRANSPORT_ERRORS' do
    it 'names the transport failures preserved across zero-item hops', :aggregate_failures do
      expect(described_class::TERMINAL_TRANSPORT_ERRORS).to include(
        Html2rss::RequestService::RequestTimedOut,
        Html2rss::RequestService::BlockedSurfaceDetected,
        Html2rss::RequestService::ConnectionFailed
      )
    end
  end

  describe Html2rss::FeedPipeline::AutoStrategy::AttemptState do
    subject(:state) { described_class.new }

    it 'keeps RequestTimedOut after a later hop records zero items', :aggregate_failures do
      timed_out = Html2rss::RequestService::RequestTimedOut.new('timed out')
      state.record_error(strategy: :default, error: timed_out)
      state.record_items(strategy: :botasaurus, items_count: 0)

      expect(state.last_error).to be_nil
      expect(state.terminal_transport_error).to eq(timed_out)
    end

    it 'keeps BlockedSurfaceDetected after a later hop records zero items', :aggregate_failures do
      blocked = Html2rss::RequestService::BlockedSurfaceDetected.new('Blocked surface detected')
      state.record_error(strategy: :default, error: blocked)
      state.record_items(strategy: :botasaurus, items_count: 0)

      expect(state.last_error).to be_nil
      expect(state.terminal_transport_error).to eq(blocked)
    end

    it 'records transport metadata for an Html2rss::Error subclass' do
      error = Class.new(Html2rss::Error).new('plain')
      error.transport_meta = { 'error_category' => 'denied' }
      state.record_error(strategy: :default, error:, elapsed_ms: 12)

      expect(state.attempts.last).to include(transport_meta: { 'error_category' => 'denied' }, elapsed_ms: 12)
    end

    it 'records the error kind as data next to the class name for telemetry' do
      state.record_error(strategy: :default, error: Html2rss::RequestService::RequestTimedOut.new('slow'),
                         elapsed_ms: 3)

      expect(state.attempts.last).to eq(strategy: :default, items_count: nil, elapsed_ms: 3,
                                        error_class: 'Html2rss::RequestService::RequestTimedOut', error_kind: :timeout)
    end

    it 'records no error fields for an item hop' do
      state.record_items(strategy: :default, items_count: 2)

      expect(state.attempts.last).to eq(strategy: :default, items_count: 2, error_class: nil)
    end

    it 'remembers a non-terminal error without storing it as terminal transport' do
      error = Html2rss::RequestService::UnsupportedResponseContentType.new('boom')
      state.record_error(strategy: :default, error:)

      expect(state).to have_attributes(last_error: error, terminal_transport_error: nil)
    end

    it 'keeps a subclass of a terminal transport error' do
      error = Class.new(Html2rss::RequestService::RequestTimedOut).new('timed out')
      state.record_error(strategy: :default, error:)

      expect(state.terminal_transport_error).to eq(error)
    end

    it 're-raises the last error with the attempts attached', :aggregate_failures do
      error = Html2rss::RequestService::UnsupportedResponseContentType.new('boom')
      state.record_error(strategy: :default, error:)

      expect { state.raise_failure! }.to raise_error(error) { expect(error.attempts).to eq(state.attempts) }
    end

    it 'raises NoFeedItemsExtracted when nothing failed' do
      expect { state.raise_failure! }.to raise_error(Html2rss::NoFeedItemsExtracted)
    end

    it 'classifies the last response on an empty failure', :aggregate_failures do
      response = page_response('<html></html>')
      state.remember_response(response)
      allow(Html2rss::AutoSource::Assessment).to receive(:surface_category_for).and_return(:app_shell)

      expect { state.raise_failure! }.to raise_error(have_attributes(surface_category: :app_shell))
      expect(Html2rss::AutoSource::Assessment).to have_received(:surface_category_for).with(response:)
    end

    it 'outlines the last response on an empty failure' do
      state.remember_response(page_response("<body>#{"<div class='entry-header'><a href='/a'>A</a></div>" * 2}</body>"))

      expect { state.raise_failure! }
        .to raise_error(have_attributes(dom_outline: [include(selector: 'div.entry-header', count: 2)]))
    end

    it 'starts with no attempts, result, or resolution state', :aggregate_failures do
      expect(state).to have_attributes(
        attempts: [], result: nil, last_response: nil, last_error: nil,
        terminal_transport_error: nil, entry_resolution: nil
      )
      expect(state).to have_attributes(succeeded?: false, aborted?: false, resolution_tried?: false)
    end

    it 'ignores a Botasaurus configuration error when choosing the failure to raise', :aggregate_failures do
      state.record_error(strategy: :botasaurus, error: Html2rss::RequestService::BotasaurusConfigurationError.new('x'))

      expect { state.raise_failure! }.to raise_error(Html2rss::NoFeedItemsExtracted)
    end

    it 'stores the diagnostic built from the entry resolution result and marks the tournament run',
       :aggregate_failures do
      diag = instance_double(Html2rss::AutoSource::EntryResolution::Diag)
      allow(Html2rss::AutoSource::EntryResolution::Diag).to receive(:from_result).with(:resolution).and_return(diag)

      expect { state.remember_entry_resolution(:resolution) }.to change(state, :resolution_tried?).from(false).to(true)
      expect(state.entry_resolution).to be(diag)
    end

    it 'succeeds with the extraction, the attempts and the entry resolution diagnostic', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      diag = instance_double(Html2rss::AutoSource::EntryResolution::Diag)
      allow(Html2rss::AutoSource::EntryResolution::Diag).to receive(:from_result).and_return(diag)
      extraction = Html2rss::FeedPipeline::Extraction.new(articles: [], dedup_dropped: 2, admission_drops: {},
                                                          feed_channel: nil)
      state.remember_entry_resolution(:resolution)
      state.record_items(strategy: :default, items_count: 0)
      state.succeed!(response: :response, extraction:, selected_strategy: :default, attempt_count: 1, scrape_target: :t)

      expect(state.result).to have_attributes(entry_resolution: diag, dedup_dropped: 2, scrape_target: :t,
                                              strategy_attempts: state.attempts, response: :response)
    end

    it 'omits elapsed time and transport metadata when they are absent', :aggregate_failures do
      state.record_items(strategy: :default, items_count: 2, transport_meta: {}, elapsed_ms: nil)

      expect(state.attempts.last).to eq(strategy: :default, items_count: 2, error_class: nil)
    end
  end

  describe 'transport failure preservation through the auto chain' do # rubocop:disable RSpec/MultipleMemoizedHelpers
    let(:build_response) do
      lambda do |body:, url: 'https://example.com/news', headers: { 'content-type' => 'text/html' }, status: 200,
                 transport_meta: {}|
        Html2rss::RequestService::Response.new(
          body:,
          url: Html2rss::Url.from_absolute(url),
          headers:,
          status:,
          transport_meta:
        )
      end
    end
    let(:base_config) do
      {
        channel: { url: 'https://example.com/news', title: 'Example News' },
        selectors: {
          items: { selector: 'article' },
          title: { selector: 'h1' }
        }
      }
    end
    let(:config) { base_config.merge(strategy: :auto, request: { max_requests: 3 }) }
    let(:pipeline) { Html2rss::FeedPipeline.new(config) }
    let(:empty_response) { build_response.call(body: '<html><body><div>empty</div></body></html>') }
    let(:item_response) do
      build_response.call(body: '<html><body><article><a href="/n/bota"><h1>bota</h1></a></article></body></html>')
    end
    let(:strategy_results) { {} }

    before do
      allow(Html2rss::Log).to receive(:info)
      allow(Html2rss::Log).to receive(:warn)
      allow(Html2rss::Log).to receive(:debug)
      allow(Html2rss::RequestService).to receive(:execute) do |ctx, strategy:|
        ctx.budget.consume!
        result = strategy_results.fetch(strategy)
        raise result if result.is_a?(Exception)

        result
      end
    end

    context 'when default times out and botasaurus extracts zero items' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:strategy_results) do
        {
          default: Html2rss::RequestService::RequestTimedOut.new('timed out'),
          botasaurus: empty_response
        }
      end

      it 'logs the timeout before the next strategy', :aggregate_failures do
        expect { pipeline.to_result }.to raise_error(Html2rss::RequestService::RequestTimedOut)
        expect(Html2rss::Log).to have_received(:info).with(a_string_including('auto fallback default -> botasaurus'))
      end

      # rubocop:disable-next RSpec/ExampleLength -- structured payload and no-warn check
      it 'logs a structured timeout event for the failed hop', :aggregate_failures do
        expect { pipeline.to_result }.to raise_error(Html2rss::RequestService::RequestTimedOut)
        expect(Html2rss::Log).to have_received(:info).with(
          a_string_including('"event_name":"auto_fallback.timeout"', '"strategy":"default"',
                             '"next_strategy":"botasaurus"',
                             '"error_class":"Html2rss::RequestService::RequestTimedOut"')
        )
        expect(Html2rss::Log).not_to have_received(:warn)
      end

      # rubocop:disable-next RSpec/ExampleLength -- attempts for both hops
      it 're-raises RequestTimedOut with both attempts attached', :aggregate_failures do
        expect { pipeline.to_result }.to raise_error(Html2rss::RequestService::RequestTimedOut) do |error|
          expect(error.attempts).to include(
            hash_including(
              strategy: :default,
              error_class: 'Html2rss::RequestService::RequestTimedOut',
              elapsed_ms: be < 10_000
            ),
            hash_including(strategy: :botasaurus, items_count: 0, error_class: nil, elapsed_ms: be < 10_000)
          )
        end
      end
    end

    context 'when default connection fails and botasaurus extracts zero items' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:strategy_results) do
        {
          default: Html2rss::RequestService::ConnectionFailed.new('connection refused'),
          botasaurus: empty_response
        }
      end

      # rubocop:disable-next RSpec/ExampleLength -- structured payload and no-timeout check
      it 'logs a structured error event for the failed hop', :aggregate_failures do
        expect { pipeline.to_result }.to raise_error(Html2rss::RequestService::ConnectionFailed)
        expect(Html2rss::Log).to have_received(:warn).with(
          a_string_including('"event_name":"auto_fallback.error"', '"host":"example.com"', '"strategy":"default"',
                             '"next_strategy":"botasaurus"',
                             '"error_class":"Html2rss::RequestService::ConnectionFailed"')
        )
        expect(Html2rss::Log).not_to have_received(:info).with(a_string_including('auto_fallback.timeout'))
      end

      # rubocop:disable-next RSpec/ExampleLength -- attempts for both hops
      it 're-raises ConnectionFailed with both attempts attached', :aggregate_failures do
        expect { pipeline.to_result }.to raise_error(Html2rss::RequestService::ConnectionFailed) do |error|
          expect(error.attempts).to include(
            hash_including(
              strategy: :default,
              error_class: 'Html2rss::RequestService::ConnectionFailed',
              elapsed_ms: be < 10_000
            ),
            hash_including(strategy: :botasaurus, items_count: 0, error_class: nil, elapsed_ms: be < 10_000)
          )
        end
      end
    end

    context 'when default times out and botasaurus extracts items' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:strategy_results) do
        {
          default: Html2rss::RequestService::RequestTimedOut.new('timed out'),
          botasaurus: item_response
        }
      end

      it 'succeeds with the later hop items' do
        expect(pipeline.to_result.to_rss.items.map(&:title)).to eq(['bota'])
      end

      it 'logs the strategy selected after more than one attempt', :aggregate_failures do
        pipeline.to_result

        expect(Html2rss::Log).to have_received(:info).with(
          a_string_including('"event_name":"auto_fallback.selected"', '"strategy":"botasaurus"',
                             '"attempt_count":2', '"host":"example.com"')
        )
      end

      it 'passes the effective URL into the request session' do
        allow(pipeline).to receive(:request_session_for).and_call_original
        pipeline.to_result

        expect(pipeline).to have_received(:request_session_for).with(
          kind_of(Html2rss::Config), hash_including(scrape_url: 'https://example.com/news')
        ).at_least(:once)
      end
    end

    context 'when the first strategy finds items' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:strategy_results) do
        { default: item_response, botasaurus: item_response }
      end

      # rubocop:disable-next RSpec/ExampleLength -- positive hop plus silence checks
      it 'stops after the positive hop', :aggregate_failures do
        result = pipeline.to_result

        expect(result.to_rss.items.map(&:title)).to eq(['bota'])
        expect(result.status).to have_attributes(selected_strategy: :default, admission_drops: {})
        expect(Html2rss::RequestService).not_to have_received(:execute).with(anything, strategy: :botasaurus)
        expect(Html2rss::Log).not_to have_received(:info).with(a_string_including('auto_fallback.zero_items'))
        expect(Html2rss::Log).not_to have_received(:info).with(a_string_including('auto_fallback.selected'))
      end

      it 'keeps the followed native feed channel facts and scrape target of the positive hop', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        facts = Html2rss::Syndication::ChannelFacts.new(author: 'Feed Author')
        allow(pipeline).to receive(:extract).and_wrap_original do |original, **kwargs|
          original.call(**kwargs).with(feed_channel: facts)
        end
        outcome = pipeline.to_outcome_and_result.first

        expect(outcome.feed_channel).to be(facts)
        expect(outcome.scrape_target).to have_attributes(effective_url: outcome.response.url.to_s)
      end
    end

    context 'when every hop extracts zero items with no terminal transport error' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:strategy_results) do
        {
          default: empty_response,
          botasaurus: empty_response
        }
      end

      it 'raises NoFeedItemsExtracted' do
        expect { pipeline.to_result }.to raise_error(Html2rss::NoFeedItemsExtracted)
      end

      # rubocop:disable-next RSpec/ExampleLength -- fallback log and the last-hop silence
      it 'logs the fallback before the next strategy', :aggregate_failures do
        expect { pipeline.to_result }.to raise_error(Html2rss::NoFeedItemsExtracted)
        expect(Html2rss::Log).to have_received(:info).with(a_string_including('auto fallback default -> botasaurus'))
        expect(Html2rss::Log).not_to have_received(:info).with(a_string_including('botasaurus ->'))
        expect(Html2rss::Log).to have_received(:debug).with(
          a_string_including('Html2rss::FeedPipeline::AutoStrategy: strategy=default items=0')
        )
      end

      # rubocop:disable-next RSpec/ExampleLength -- debug label plus structured payload
      it 'logs the zero-item hop with its budget remaining', :aggregate_failures do
        expect { pipeline.to_result }.to raise_error(Html2rss::NoFeedItemsExtracted)
        expect(Html2rss::Log).to have_received(:debug).with(
          a_string_matching(/strategy=default items=0 .* budget_remaining=\d+\.\d{3}\z/)
        )
        expect(Html2rss::Log).to have_received(:info).with(
          a_string_including('"event_name":"auto_fallback.zero_items"', '"strategy":"default"',
                             '"next_strategy":"botasaurus"')
        )
      end

      # rubocop:disable-next RSpec/ExampleLength -- resolution kwargs stay in one example
      it 'asks entry resolution with the hop inputs and the slots left after a later strategy', :aggregate_failures do
        allow(Html2rss::AutoSource::EntryResolution).to receive(:call).and_call_original

        expect { pipeline.to_result }.to raise_error(Html2rss::NoFeedItemsExtracted)
        # 3 requests: default leaves 2, one reserved for botasaurus; botasaurus is last and keeps its 1.
        expect(Html2rss::AutoSource::EntryResolution).to have_received(:call).with(
          response: kind_of(Html2rss::RequestService::Response), session: kind_of(Html2rss::RequestSession),
          config: kind_of(Html2rss::Config), articles: kind_of(Array), slots: 1
        ).twice
      end
    end

    context 'when default returns deterministic HTTP 404' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:strategy_results) do
        {
          default: build_response.call(
            body: '<html><body><h1>404 Not Found</h1></body></html>',
            status: 404,
            transport_meta: { 'error_category' => 'not_found' }
          ),
          botasaurus: item_response
        }
      end

      it 'raises DeterministicHttpStatus before extraction or the next strategy', :aggregate_failures do
        expect { pipeline.to_result }.to raise_error(Html2rss::RequestService::DeterministicHttpStatus)
        expect(Html2rss::RequestService).not_to have_received(:execute).with(anything, strategy: :botasaurus)
        expect(Html2rss::Log).not_to have_received(:info).with(a_string_including('auto_fallback.zero_items'))
      end
    end

    context 'when the last strategy raises' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:strategy_results) do
        {
          default: empty_response,
          botasaurus: Html2rss::RequestService::ConnectionFailed.new('late')
        }
      end

      it 'does not log a next hop after the last strategy', :aggregate_failures do
        expect { pipeline.to_result }.to raise_error(Html2rss::RequestService::ConnectionFailed, 'late')
        expect(Html2rss::Log).not_to have_received(:warn).with(a_string_including('botasaurus ->'))
      end
    end

    context 'when default raises a contract error' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:strategy_results) do
        {
          default: Html2rss::RequestService::Context::InvalidError.new('bad context'),
          botasaurus: item_response
        }
      end

      it 'propagates instead of falling back', :aggregate_failures do
        expect { pipeline.to_result }.to raise_error(Html2rss::ContractError)
        expect(Html2rss::RequestService).not_to have_received(:execute).with(anything, strategy: :botasaurus)
      end
    end

    context 'when the session cannot be opened' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:strategy_results) { { botasaurus: item_response } }

      before do
        allow(pipeline).to receive(:request_session_for).and_wrap_original do |original, *args, strategy:, **kwargs|
          raise Html2rss::Url::InvalidUrlError, 'bad url' if strategy == :default

          original.call(*args, strategy:, **kwargs)
        end
      end

      it 'falls back to the next strategy without logging a fallback hop', :aggregate_failures do
        expect(pipeline.to_result.status.selected_strategy).to eq(:botasaurus)
        expect(Html2rss::Log).not_to have_received(:warn)
        expect(Html2rss::Log).not_to have_received(:info).with(a_string_including('auto_fallback.error'))
      end
    end

    context 'when default raises a non-fallback error' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:strategy_results) do
        {
          default: Html2rss::RequestService::InvalidUrl.new('bad url'),
          botasaurus: item_response
        }
      end

      it 'aborts before the next strategy', :aggregate_failures do
        expect { pipeline.to_result }.to raise_error(Html2rss::RequestService::InvalidUrl) do |error|
          expect(error.attempts).to include(hash_including(strategy: :default, elapsed_ms: be < 10_000))
        end
        expect(Html2rss::RequestService).not_to have_received(:execute).with(anything, strategy: :botasaurus)
      end
    end
  end
end
