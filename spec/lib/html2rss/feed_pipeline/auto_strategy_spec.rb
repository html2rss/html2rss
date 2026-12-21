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

    # rubocop:disable-next RSpec/ExampleLength -- full attempt row plus failure state
    it 'records a skipped hop as its stand-in error plus the skip reason', :aggregate_failures do
      error = Html2rss::RequestService::RequestTimedOut.new('skipped')
      state.record_skip(strategy: :default, error:, reason: :recent_timeout)

      expect(state.attempts).to eq([{ strategy: :default, items_count: nil, error_kind: :timeout,
                                      error_class: 'Html2rss::RequestService::RequestTimedOut',
                                      skipped: :recent_timeout }])
      expect(state).to have_attributes(last_error: error, terminal_transport_error: error)
    end

    it 'reports whether it skipped a hop', :aggregate_failures do
      timed_out = Html2rss::RequestService::RequestTimedOut.new('slow')
      state.record_error(strategy: :default, error: timed_out)
      expect(state.skipped?).to be false

      state.record_skip(strategy: :default, error: timed_out, reason: :recent_timeout)
      expect(state.skipped?).to be true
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

    it 'raises NoItemsError when nothing failed' do
      expect { state.raise_failure! }.to raise_error(Html2rss::NoItemsError)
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
      state.record_error(strategy: :botasaurus, error: Html2rss::RequestService::BotasaurusNotConfigured.new('x'))

      expect { state.raise_failure! }.to raise_error(Html2rss::NoItemsError)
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

      it 'raises NoItemsError' do
        expect { pipeline.to_result }.to raise_error(Html2rss::NoItemsError)
      end

      # rubocop:disable-next RSpec/ExampleLength -- fallback log and the last-hop silence
      it 'logs the fallback before the next strategy', :aggregate_failures do
        expect { pipeline.to_result }.to raise_error(Html2rss::NoItemsError)
        expect(Html2rss::Log).to have_received(:info).with(a_string_including('auto fallback default -> botasaurus'))
        expect(Html2rss::Log).not_to have_received(:info).with(a_string_including('botasaurus ->'))
        expect(Html2rss::Log).to have_received(:debug).with(
          a_string_including('Html2rss::FeedPipeline::AutoStrategy: strategy=default items=0')
        )
      end

      # rubocop:disable-next RSpec/ExampleLength -- debug label plus structured payload
      it 'logs the zero-item hop with its budget remaining', :aggregate_failures do
        expect { pipeline.to_result }.to raise_error(Html2rss::NoItemsError)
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

        expect { pipeline.to_result }.to raise_error(Html2rss::NoItemsError)
        # 3 requests: default leaves 2, one reserved for botasaurus; botasaurus is last and keeps its 1.
        expect(Html2rss::AutoSource::EntryResolution).to have_received(:call).with(
          response: kind_of(Html2rss::RequestService::Response), session: kind_of(Html2rss::RequestSession),
          config: kind_of(Html2rss::Config), articles: kind_of(Array), slots: 1,
          entry_url: kind_of(String)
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
          raise Html2rss::InvalidUrl, 'bad url' if strategy == :default

          original.call(*args, strategy:, **kwargs)
        end
      end

      it 'falls back to the next strategy without logging a fallback hop', :aggregate_failures do
        expect(pipeline.to_result.status.selected_strategy).to eq(:botasaurus)
        expect(Html2rss::Log).not_to have_received(:warn)
        expect(Html2rss::Log).not_to have_received(:info).with(a_string_including('auto_fallback.error'))
      end
    end

    [false, true].each do |temporary|
      context "when the host is unresolvable (temporary: #{temporary})" do # rubocop:disable RSpec/MultipleMemoizedHelpers
        let(:strategy_results) do
          {
            default: Html2rss::RequestService::UnresolvableHost.new('example.com', temporary:),
            botasaurus: item_response
          }
        end

        it 'aborts without the slow browser fallback', :aggregate_failures do
          expect { pipeline.to_result }.to raise_error(Html2rss::RequestService::UnresolvableHost)
          expect(Html2rss::RequestService).not_to have_received(:execute).with(anything, strategy: :botasaurus)
        end
      end
    end

    context 'when default raises a non-fallback error' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:strategy_results) do
        {
          default: Html2rss::RequestService::UnsupportedUrlScheme.new('bad url'),
          botasaurus: item_response
        }
      end

      it 'aborts before the next strategy', :aggregate_failures do
        expect { pipeline.to_result }.to raise_error(Html2rss::RequestService::UnsupportedUrlScheme) do |error|
          expect(error.attempts).to include(hash_including(strategy: :default, elapsed_ms: be < 10_000))
        end
        expect(Html2rss::RequestService).not_to have_received(:execute).with(anything, strategy: :botasaurus)
      end
    end

    context 'when the plain fetch of the URL timed out recently' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:strategy_results) do
        { default: Html2rss::RequestService::RequestTimedOut.new('timed out'), botasaurus: item_response }
      end
      let(:clock) { { now: 1_000.0 } }
      let(:run) { ->(overrides = {}) { Html2rss::FeedPipeline.new(config.merge(overrides)).to_result } }

      before do
        allow(Html2rss::RequestService).to receive(:botasaurus_configured?).and_return(true)
        allow(Process).to receive(:clock_gettime).and_call_original
        allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { clock[:now] }
        run.call
      end

      it 'makes no plain request on the next auto run and reaches botasaurus', :aggregate_failures do
        expect(run.call.to_rss.items.map(&:title)).to eq(['bota'])
        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :default).once
        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :botasaurus).twice
      end

      # rubocop:disable-next RSpec/ExampleLength -- full skipped attempt row
      it 'reports the skipped plain hop as a timeout in the attempts', :aggregate_failures do
        status = run.call.status

        expect(status).to have_attributes(selected_strategy: :botasaurus, attempt_count: 2)
        expect(status.strategy_attempts.first).to eq(
          strategy: :default, items_count: nil, error_class: 'Html2rss::RequestService::RequestTimedOut',
          error_kind: :timeout, skipped: :recent_timeout
        )
      end

      # rubocop:disable-next RSpec/ExampleLength -- structured payload
      it 'logs the skip' do
        run.call

        expect(Html2rss::Log).to have_received(:info).with(
          a_string_including('"event_name":"auto_fallback.skipped"', '"host":"example.com"', '"strategy":"default"',
                             '"next_strategy":"botasaurus"', '"reason":"recent_timeout"',
                             '"error_class":"Html2rss::RequestService::RequestTimedOut"',
                             '"message":"Html2rss::FeedPipeline::AutoStrategy: auto skipped default -> botasaurus ' \
                             'after a recent timeout host=example.com elapsed=0.000s budget_remaining=30.000"')
        )
      end

      it 'still fails with RequestTimedOut when botasaurus extracts zero items' do
        strategy_results[:botasaurus] = empty_response

        expect do
          run.call
        end.to raise_error(Html2rss::RequestService::RequestTimedOut, /\Adefault fetch timed out within the last 300s/)
      end

      it 'fetches plainly again once the memo expired' do
        clock[:now] += Html2rss::FeedPipeline::AutoStrategy::TimeoutMemo::TTL_SECONDS
        run.call

        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :default).twice
      end

      it 'fetches plainly under a request policy with another cache key' do
        run.call(request: { max_requests: 3, max_redirects: 1 })

        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :default).twice
      end

      it 'fetches plainly when botasaurus is not configured' do
        allow(Html2rss::RequestService).to receive(:botasaurus_configured?).and_return(false)
        run.call

        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :default).twice
      end

      it 'tries plainly again after the scraper was unavailable behind a skip', :aggregate_failures do
        strategy_results[:botasaurus] = Html2rss::RequestService::BotasaurusConnectionFailed.new('down')
        2.times { expect { run.call }.to raise_error(Html2rss::RequestService::RequestTimedOut) }

        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :default).twice
      end

      it 'tries plainly again after a botasaurus environment error behind a skip', :aggregate_failures do
        strategy_results[:botasaurus] = Html2rss::RequestService::BotasaurusNotConfigured.new('bad url')
        2.times { expect { run.call }.to raise_error(Html2rss::Error) }

        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :default).twice
      end

      it 'fetches plainly for another URL' do
        run.call(channel: { url: 'https://example.com/other', title: 'Other' })

        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :default).twice
      end

      it 'keeps skipping after another botasaurus failure behind a skip', :aggregate_failures do
        strategy_results[:botasaurus] = Html2rss::RequestService::BotasaurusServiceFailed.new('bad payload')
        2.times { expect { run.call }.to raise_error(Html2rss::RequestService::RequestTimedOut) }

        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :default).once
      end

      it 'fetches plainly when no later hop exists', :aggregate_failures do
        stub_const('Html2rss::FeedPipeline::AutoStrategy::CHAIN', %i[default])

        expect { run.call }.to raise_error(Html2rss::RequestService::RequestTimedOut, 'timed out')
        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :default).twice
      end

      it 'skips only the plain hop' do
        stub_const('Html2rss::FeedPipeline::AutoStrategy::CHAIN', %i[botasaurus default])
        run.call

        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :botasaurus).twice
      end

      it 'fetches plainly under the explicit default strategy', :aggregate_failures do
        expect { run.call(strategy: :default) }.to raise_error(Html2rss::RequestService::RequestTimedOut)
        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :default).twice
      end
    end

    context 'when the plain fetch timed out under a budget below its ceiling' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:strategy_results) do
        { default: Html2rss::RequestService::RequestTimedOut.new('timed out'), botasaurus: item_response }
      end

      before do
        allow(Html2rss::RequestService).to receive(:botasaurus_configured?).and_return(true)
        allow(Process).to receive(:clock_gettime).and_call_original
        allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC).and_return(1_000.0)
      end

      it 'remembers a timeout whose budget covered exactly the ceiling' do
        2.times { Html2rss::FeedPipeline.new(config.merge(request: { max_requests: 3, total_timeout_seconds: 15 })).to_result }

        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :default).once
      end

      it 'fetches plainly on the next default-budget auto run' do
        Html2rss::FeedPipeline.new(config.merge(request: { max_requests: 3, total_timeout_seconds: 14 })).to_result
        Html2rss::FeedPipeline.new(config).to_result

        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :default).twice
      end
    end

    context 'when the scraper is unavailable on the run whose plain fetch timed out' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:strategy_results) do
        { default: Html2rss::RequestService::RequestTimedOut.new('timed out'),
          botasaurus: Html2rss::RequestService::BotasaurusConnectionFailed.new('down') }
      end

      it 'still skips the plain fetch on the next run', :aggregate_failures do
        allow(Html2rss::RequestService).to receive(:botasaurus_configured?).and_return(true)
        2.times { expect { Html2rss::FeedPipeline.new(config).to_result }.to raise_error(Html2rss::Error) }

        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :default).once
      end
    end

    # The plain hop's transient retries (HttpxStrategy) wait on a fake monotonic clock; they must stay inside its
    # connect + read ceiling (15s) so botasaurus still starts with the rest of the 30s build budget.
    context 'when the plain fetch keeps answering HTTP 503' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:clock) { { now: 1_000.0, sleeps: [], botasaurus_remaining: [] } }

      before do
        allow(Html2rss::RequestService).to receive(:botasaurus_configured?).and_return(true)
        allow(Process).to receive(:clock_gettime).and_call_original
        allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { clock[:now] + clock[:sleeps].sum }
        allow(Html2rss::RequestService::HttpxStrategy).to receive(:new).and_wrap_original do |original, ctx|
          original.call(ctx, sleeper: ->(seconds) { clock[:sleeps] << seconds })
        end
        allow(Html2rss::RequestService).to receive(:execute).and_call_original
        allow(Html2rss::RequestService).to receive(:execute).with(anything, strategy: :botasaurus) do |ctx, **|
          ctx.budget.consume!
          clock[:botasaurus_remaining] << ctx.budget.remaining_timeout_seconds
          item_response
        end
      end

      it 'retries with backoff, then falls back with the rest of the budget', :aggregate_failures do
        stub_request(:get, 'https://example.com/news').to_return(status: 503)

        expect(pipeline.to_result.to_rss.items.map(&:title)).to eq(['bota'])
        expect(clock[:sleeps]).to eq([1.0, 2.0, 4.0])
        expect(clock[:botasaurus_remaining]).to eq([23.0])
      end

      it 'stops retrying once Retry-After would outlast the plain ceiling', :aggregate_failures do
        stub_request(:get, 'https://example.com/news').to_return(status: 503, headers: { 'Retry-After' => '10' })

        attempts = pipeline.to_result.status.strategy_attempts

        expect([clock[:sleeps], clock[:botasaurus_remaining]]).to eq([[10.0], [20.0]])
        # The bare 503 settles through the normal path (no usable content type), not as a timeout.
        expect(attempts.first).to include(strategy: :default, error_kind: :upstream_status)
      end

      it 'keeps a long-rate-limited plain fetch blocked and never remembers it as a timeout', :aggregate_failures do
        stub_request(:get, 'https://example.com/news').to_return(status: 429, headers: { 'Retry-After' => '20' })

        kinds = Array.new(2) { Html2rss::FeedPipeline.new(config).to_result.status.strategy_attempts.first[:error_kind] }

        expect(kinds).to eq(%i[blocked blocked])
        expect([clock[:sleeps], clock[:botasaurus_remaining]]).to eq([[], [30.0, 30.0]])
        expect(a_request(:get, 'https://example.com/news')).to have_been_made.twice
      end
    end

    context 'when only the botasaurus entry fetch timed out' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:strategy_results) do
        { default: empty_response, botasaurus: Html2rss::RequestService::RequestTimedOut.new('timed out') }
      end

      it 'fetches plainly on the next auto run', :aggregate_failures do
        allow(Html2rss::RequestService).to receive(:botasaurus_configured?).and_return(true)
        2.times { expect { Html2rss::FeedPipeline.new(config).to_result }.to raise_error(Html2rss::Error) }

        expect(Html2rss::RequestService).to have_received(:execute).with(anything, strategy: :default).twice
      end
    end
  end
end
