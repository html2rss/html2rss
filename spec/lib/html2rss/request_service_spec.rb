# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'climate_control'

RSpec.describe Html2rss::RequestService do
  let(:error_types) do
    [
      described_class::UnknownStrategy,
      described_class::UnsupportedUrlScheme,
      described_class::RequestBudgetExceeded,
      described_class::PrivateNetworkDenied,
      described_class::CrossOriginFollowUpDenied,
      described_class::ResponseTooLarge,
      described_class::RequestTimedOut,
      described_class::ConnectionFailed,
      described_class::BotasaurusNotConfigured,
      described_class::BotasaurusConnectionFailed,
      described_class::BotasaurusServiceFailed
    ]
  end

  describe 'error types' do
    specify(:aggregate_failures) do
      expect(error_types).to all(be < Html2rss::Error)
    end
  end

  describe '.check_entry_status!' do
    let(:entry) do
      lambda do |status|
        described_class::Response.new(
          body: '<html></html>', url: Html2rss::Url.from_absolute('https://example.com/'),
          headers: { 'content-type' => 'text/html' }, status:
        )
      end
    end

    it 'raises DeterministicHttpStatus for permanent statuses', :aggregate_failures do
      [400, 404, 410, 422, 451].each do |status|
        expect { described_class.check_entry_status!(entry.call(status)) }
          .to raise_error(described_class::DeterministicHttpStatus)
      end
    end

    it 'raises BlockedSurfaceDetected carrying the status for refusal statuses', :aggregate_failures do
      [401, 403, 429].each do |status|
        expect { described_class.check_entry_status!(entry.call(status)) }
          .to raise_error(described_class::BlockedSurfaceDetected, "HTTP #{status} for https://example.com/")
      end
    end

    it 'carries the refusal status on the error', :aggregate_failures do
      expect { described_class.check_entry_status!(entry.call(429)) }
        .to raise_error(described_class::BlockedSurfaceDetected) { |error|
          expect(error.diagnostics).to eq(status: 429, entry_url: error.url.to_s)
          expect(error.url).to be_a(Html2rss::Url)
        }
    end

    it 'passes every other status', :aggregate_failures do
      [200, 204, 301, 304, 402, 500, 503].each do |status|
        expect { described_class.check_entry_status!(entry.call(status)) }.not_to raise_error
      end
    end
  end

  describe 'RequestTimedOut' do
    it 'exposes optional timeout_phase', :aggregate_failures do
      timed_out = described_class::RequestTimedOut.new('timed out', timeout_phase: 'work')
      transport = described_class::RequestTimedOut.new('timed out')

      expect(timed_out.timeout_phase).to eq('work')
      expect(timed_out.message).to eq('timed out')
      expect(transport.timeout_phase).to be_nil
    end
  end

  describe '.default_strategy_name' do
    # rubocop:disable-next RSpec/ExampleLength -- registered strategy + migration alias matrix
    specify(:aggregate_failures) do
      expect(described_class.default_strategy_name).to be :default
      expect(described_class.strategy_registered?(:default)).to be true
      expect(described_class.strategy_registered?(:httpx)).to be true
      expect(described_class.strategy_registered?(:faraday)).to be true
      expect(described_class.strategy_registered?(:botasaurus)).to be true
      expect(described_class.strategy_registered?(:browserless)).to be true
    end

    it 'maps every registered name to a strategy class and an unknown name to nil', :aggregate_failures do
      classes = described_class::STRATEGY_NAMES.map { described_class.strategy_class(_1) }

      expect(classes).to all(be < described_class::Strategy)
      expect(described_class.strategy_class(:local_file)).to be described_class::LocalFileStrategy
      expect(described_class.strategy_class(:nope)).to be_nil
    end
  end

  describe '#execute' do
    subject(:execute) { described_class.execute(ctx, strategy:) }

    before { described_class.reset_deprecation_warnings! }

    let(:strategy) { :default }
    let(:ctx) do
      instance_double(
        Html2rss::RequestService::Context,
        relation: :initial,
        url: instance_double(Html2rss::Url, host: 'example.com')
      )
    end
    let(:strategy_class) { described_class::HttpxStrategy }
    let(:strategy_instance) { instance_double(strategy_class, execute: nil) }

    context 'with a known strategy' do
      it do
        allow(strategy_class).to receive(:new).with(ctx).and_return(strategy_instance)
        execute
        expect(strategy_class).to have_received(:new).with(ctx)
      end
    end

    context 'with a silent strategy alias' do
      let(:strategy) { :httpx }

      it 'delegates to HttpxStrategy without warnings', :aggregate_failures do
        allow(strategy_class).to receive(:new).with(ctx).and_return(strategy_instance)
        allow(Html2rss::Log).to receive(:warn)

        execute

        expect(strategy_class).to have_received(:new).with(ctx)
        expect(Html2rss::Log).not_to have_received(:warn)
      end
    end

    {
      faraday: ['default', described_class::HttpxStrategy],
      browserless: ['botasaurus', described_class::BotasaurusStrategy]
    }.each do |deprecated_strategy, (replacement, strategy_klass)|
      context "with a deprecated migration strategy alias (#{deprecated_strategy})" do
        let(:strategy) { deprecated_strategy }
        let(:strategy_class) { strategy_klass }

        # rubocop:disable-next RSpec/ExampleLength -- asserts structured strategy_deprecated JSON fields
        it 'emits structured strategy_deprecated and delegates to the replacement strategy', :aggregate_failures do
          allow(strategy_class).to receive(:new).with(ctx).and_return(strategy_instance)
          allow(Html2rss::Log).to receive(:warn)

          execute

          expect(strategy_class).to have_received(:new).with(ctx)
          expect(Html2rss::Log).to have_received(:warn) do |payload|
            expect(JSON.parse(payload)).to include(
              'event_name' => 'strategy_deprecated',
              'strategy' => deprecated_strategy.to_s,
              'replacement' => replacement,
              'host' => 'example.com',
              'message' => a_string_including(
                "strategy=:#{deprecated_strategy}",
                "using :#{replacement}"
              )
            )
          end
        end
      end
    end

    context 'when the same deprecated strategy and host are used on two initial requests' do
      let(:strategy) { :faraday }

      # rubocop:disable-next RSpec/ExampleLength -- two hosts plus duplicate initial execute
      it 'emits strategy_deprecated once per strategy and host', :aggregate_failures do
        allow(strategy_class).to receive(:new).and_return(strategy_instance)
        allow(Html2rss::Log).to receive(:warn)

        execute
        execute

        expect(Html2rss::Log).to have_received(:warn).once

        other_ctx = instance_double(
          Html2rss::RequestService::Context,
          relation: :initial,
          url: instance_double(Html2rss::Url, host: 'other.example.com')
        )
        allow(strategy_class).to receive(:new).with(other_ctx).and_return(strategy_instance)

        described_class.execute(other_ctx, strategy: :faraday)

        expect(Html2rss::Log).to have_received(:warn).twice
      end
    end

    context 'when a follow-up context uses a deprecated strategy' do
      # rubocop:disable-next RSpec/ExampleLength -- builds initial+follow_up contexts to assert once-per-session
      it 'does not re-emit strategy_deprecated', :aggregate_failures do
        budget = described_class::Budget.new(max_requests: 2, total_timeout_seconds: 60)
        initial = described_class::Context.new(url: 'https://example.com/news', budget:)
        follow_up = initial.follow_up(url: 'https://example.com/news?page=2', relation: :pagination)
        allow(described_class::HttpxStrategy).to receive(:new).and_return(strategy_instance)
        allow(Html2rss::Log).to receive(:warn)

        described_class.execute(initial, strategy: :faraday)
        described_class.execute(follow_up, strategy: :faraday)

        expect(Html2rss::Log).to have_received(:warn).once
      end
    end

    context 'with an unknown strategy' do
      let(:strategy) { :unknown }

      it do
        expect { execute }.to raise_error(Html2rss::RequestService::UnknownStrategy)
      end
    end
  end

  describe '.strategy_registered?' do
    context 'when the strategy is registered' do
      it 'returns true' do
        expect(described_class.strategy_registered?(:default)).to be true
      end
    end

    context 'when the strategy is not registered' do
      it 'returns false' do
        expect(described_class.strategy_registered?(:unknown)).to be false
      end
    end

    context 'when the strategy name is a string' do
      it 'returns true for a registered strategy' do
        expect(described_class.strategy_registered?('default')).to be true
      end

      it 'returns false for an unregistered strategy' do
        expect(described_class.strategy_registered?('unknown')).to be false
      end
    end
  end

  describe '.cookie_store / .cookie_store=' do
    after { described_class.cookie_store = nil }

    it 'defaults to one memoized in-memory store', :aggregate_failures do
      described_class.cookie_store = nil

      first = described_class.cookie_store

      expect(first).to be_a(described_class::CookieStore)
      expect(described_class.cookie_store).to be(first)
    end

    it 'swaps in a custom store and restores a fresh default on nil', :aggregate_failures do
      custom = described_class::CookieStore.new
      described_class.cookie_store = custom
      expect(described_class.cookie_store).to be(custom)
      described_class.cookie_store = nil
      expect(described_class.cookie_store).not_to be(custom)
    end
  end

  describe '.response_cache / .response_cache=' do
    let(:strategy_instance) { instance_double(described_class::HttpxStrategy) }
    let(:relation) { :initial }
    let(:context) do
      instance_double(
        Html2rss::RequestService::Context,
        relation:, headers: { 'accept' => 'text/html' }, request: {}, policy: Html2rss::RequestService::Policy.default,
        url: instance_double(Html2rss::Url, host: 'example.com', to_s: 'https://example.com/')
      )
    end

    before do
      allow(described_class::HttpxStrategy).to receive(:new).and_return(strategy_instance)
      allow(strategy_instance).to receive(:execute).and_return(
        described_class::Response.new(body: '<html></html>', url: 'https://example.com/', status: 200)
      )
    end

    after { described_class.response_cache = nil }

    it 'is off by default and fetches every time', :aggregate_failures do
      2.times { described_class.execute(context, strategy: :default) }

      expect(described_class.response_cache).to be_nil
      expect(strategy_instance).to have_received(:execute).twice
    end

    it 'fetches an initial request once and hands out independent replicas', :aggregate_failures do
      described_class.response_cache = Html2rss::RequestService::ResponseCache.new(ttl: 60)
      first, second = Array.new(2) { described_class.execute(context, strategy: :default) }

      expect(strategy_instance).to have_received(:execute).once
      expect([second.body, second.equal?(first)]).to eq([first.body, false])
    end

    it 'hands the first caller a copy too, not the strategy response' do
      described_class.response_cache = Html2rss::RequestService::ResponseCache.new(ttl: 60)
      live = strategy_instance.execute
      returned = described_class.execute(context, strategy: :default)

      expect(returned).not_to be(live)
    end

    it 'never serves a response fetched under a different policy', :aggregate_failures do
      described_class.response_cache = Html2rss::RequestService::ResponseCache.new(ttl: 60)
      described_class.execute(context, strategy: :default)
      allow(context).to receive(:policy).and_return(Html2rss::RequestService::Policy.new(allow_private_networks: true))
      described_class.execute(context, strategy: :default)

      expect(strategy_instance).to have_received(:execute).twice
    end

    describe 'cache key' do
      let(:keys) { [] }

      before do
        recorder = instance_double(Html2rss::RequestService::ResponseCache)
        allow(recorder).to receive(:fetch) { |key, &fetch| fetch.call.tap { keys << key } }
        described_class.response_cache = recorder
      end

      it 'is a digest that hides credentials' do
        allow(context).to receive(:headers).and_return({ 'authorization' => 'Bearer secret' })
        described_class.execute(context, strategy: :default)

        expect(keys.first).to match(/\A\h{64}\z/)
      end

      it 'is stable for identical requests' do
        2.times { described_class.execute(context, strategy: :default) }

        expect(keys.uniq.size).to eq(1)
      end

      it 'varies with the strategy' do
        allow(described_class::BotasaurusStrategy).to receive(:new).and_return(strategy_instance)
        %i[default botasaurus].each { |strategy| described_class.execute(context, strategy:) }

        expect(keys.uniq.size).to eq(2)
      end

      {
        headers: { 'accept' => 'x/y' },
        request: { 'wait' => 1 },
        url: Html2rss::Url.from_absolute('https://a.test/'),
        policy: Html2rss::RequestService::Policy.new(max_redirects: 1)
      }.each do |field, value|
        it "varies with #{field}" do
          described_class.execute(context, strategy: :default)
          allow(context).to receive(field).and_return(value)
          described_class.execute(context, strategy: :default)

          expect(keys.uniq.size).to eq(2)
        end
      end
    end

    context 'with a follow-up request' do
      let(:relation) { :pagination }

      it 'never caches', :aggregate_failures do
        described_class.response_cache = Html2rss::RequestService::ResponseCache.new(ttl: 60)
        2.times { described_class.execute(context, strategy: :default) }

        expect(strategy_instance).to have_received(:execute).twice
      end
    end
  end

  describe 'response cache key' do
    let(:budget) { Html2rss::RequestService::Budget.new(max_requests: 1, total_timeout_seconds: 60) }

    def key_for(request)
      ctx = Html2rss::RequestService::Context.new(url: 'https://example.com/', budget:, request:)
      described_class.send(:response_cache_key, ctx, :botasaurus)
    end

    it 'ignores the botasaurus caller label', :aggregate_failures do
      expect(key_for({ botasaurus: { caller: 'create', lang: 'de' } }))
        .to eq(key_for({ botasaurus: { caller: 'refresh', lang: 'de' } }))
      expect(key_for({ botasaurus: { caller: 'create' } })).to eq(key_for({ botasaurus: {} }))
    end

    it 'still separates other botasaurus options' do
      expect(key_for({ botasaurus: { lang: 'de' } })).not_to eq(key_for({ botasaurus: { lang: 'en' } }))
    end
  end

  describe '.observe_cache_hits' do
    let(:strategy_instance) { instance_double(described_class::HttpxStrategy) }
    let(:context) do
      Html2rss::RequestService::Context.new(
        url: 'https://example.com/', budget: Html2rss::RequestService::Budget.new(max_requests: 1,
                                                                                  total_timeout_seconds: 60)
      )
    end

    before do
      allow(described_class::HttpxStrategy).to receive(:new).and_return(strategy_instance)
      allow(strategy_instance).to receive(:execute).and_return(
        described_class::Response.new(body: '<html></html>', url: 'https://example.com/', status: 200)
      )
      described_class.response_cache = Html2rss::RequestService::ResponseCache.new(ttl: 60)
    end

    after { described_class.response_cache = nil }

    it 'returns the result and the ages of cached fetches, including on spawned threads' do
      described_class.execute(context)
      thread = -> { Thread.new { described_class.execute(context) }.join } # rubocop:disable ThreadSafety/NewThread -- proves inheritance

      expect(described_class.observe_cache_hits { thread.call && :done }).to eq([:done, [0]])
    end

    it 'reports nothing for live fetches and stops observing afterwards', :aggregate_failures do
      _result, ages = described_class.observe_cache_hits { described_class.execute(context) }
      described_class.execute(context)

      expect(ages).to eq([])
      expect(Fiber[:html2rss_cache_hits]).to be_nil
    end
  end

  describe '.botasaurus_configured?' do
    before { allow(ENV).to receive(:[]).and_call_original }

    it 'is true when BOTASAURUS_SCRAPER_URL carries a value' do
      allow(ENV).to receive(:[]).with('BOTASAURUS_SCRAPER_URL').and_return('http://localhost:3000')

      expect(described_class.botasaurus_configured?).to be(true)
    end

    it 'is false when BOTASAURUS_SCRAPER_URL is unset' do
      allow(ENV).to receive(:[]).with('BOTASAURUS_SCRAPER_URL').and_return(nil)

      expect(described_class.botasaurus_configured?).to be(false)
    end

    it 'is false when BOTASAURUS_SCRAPER_URL is blank after stripping whitespace' do
      allow(ENV).to receive(:[]).with('BOTASAURUS_SCRAPER_URL').and_return("  \t ")

      expect(described_class.botasaurus_configured?).to be(false)
    end
  end

  describe '.private_networks_allowed?' do
    {
      nil => false, '' => false, '0' => false, 'false' => false, 'yes' => false,
      '1' => true, 'true' => true, ' TRUE ' => true
    }.each do |value, expected|
      it "is #{expected} for HTML2RSS_ALLOW_PRIVATE_NETWORKS=#{value.inspect}" do
        ClimateControl.modify(HTML2RSS_ALLOW_PRIVATE_NETWORKS: value) do
          expect(described_class.private_networks_allowed?).to be(expected)
        end
      end
    end
  end
end
