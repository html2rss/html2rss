# frozen_string_literal: true

require 'spec_helper'
require 'climate_control'

RSpec.describe Html2rss::FeedPipeline::RuntimePolicy do
  subject(:runtime_policy) { described_class.from_config(config) }

  let(:raw_config) do
    {
      strategy: :botasaurus,
      request: { max_redirects: 8 },
      channel: { url: 'https://example.com/blog' },
      selectors: {
        items: { selector: 'article', pagination: { max_pages: 3 } },
        title: { selector: 'h2' }
      },
      auto_source: Html2rss::AutoSource::DEFAULT_CONFIG.merge(
        scraper: Html2rss::AutoSource::DEFAULT_CONFIG.fetch(:scraper).merge(
          wordpress_api: { enabled: true }
        )
      )
    }
  end

  # Default auto_source reserves NativeFeed (+1) + entry_resolution (one slot per probe)
  # on top of wordpress_api/sitemap/pagination; that baseline exceeds Policy::MAX_REQUESTS_CEILING.
  let(:request_ceiling) { Html2rss::RequestService::Policy::MAX_REQUESTS_CEILING }

  describe '.baseline_request_budget_for' do
    it 'reserves the default second auto-source page and none with max_pages: 1', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      auto = ->(extra) { { channel: { url: 'https://example.com/' }, auto_source: extra } }
      default = baseline_request_slots(auto.call({}))
      one_page = baseline_request_slots(auto.call({ max_pages: 1 }))
      three_pages = baseline_request_slots(auto.call({ max_pages: 3 }))

      expect(default - one_page).to eq(Html2rss::RequestSession::Pager.request_slots_for(Html2rss::AutoSource::DEFAULT_MAX_PAGES))
      expect(three_pages - default).to eq(1)
    end

    it 'plans one request slot for a followed meta refresh on top of the entry fetch' do # rubocop:disable RSpec/ExampleLength
      config = Html2rss::Config.from_hash({
                                            strategy: :default, channel: { url: 'https://example.com/' },
                                            selectors: { items: { selector: 'article' }, title: { selector: 'h2' } }
                                          })

      expect(described_class.baseline_request_budget_for(config))
        .to eq(1 + Html2rss::FeedPipeline::RefreshFollow::REQUEST_SLOTS)
    end
  end

  describe '.from_config' do
    context 'when max_requests is explicitly configured' do
      let(:config) { Html2rss::Config.from_hash(raw_config.merge(request: raw_config[:request].merge(max_requests: 1))) }

      it 'preserves the explicit request ceiling', :aggregate_failures do
        expect(runtime_policy.max_requests).to eq(1)
        expect(runtime_policy.max_redirects).to eq(8)
      end
    end

    context 'with HTML2RSS_ALLOW_PRIVATE_NETWORKS' do
      let(:config) { Html2rss::Config.from_hash(raw_config) }

      it 'denies private networks when unset' do
        ClimateControl.modify(HTML2RSS_ALLOW_PRIVATE_NETWORKS: nil) do
          expect(runtime_policy.allow_private_networks?).to be(false)
        end
      end

      it 'allows private networks when truthy' do
        ClimateControl.modify(HTML2RSS_ALLOW_PRIVATE_NETWORKS: '1') do
          expect(runtime_policy.allow_private_networks?).to be(true)
        end
      end
    end

    context 'when max_requests is omitted' do
      let(:config) { Html2rss::Config.from_hash(raw_config) }

      # rubocop:disable-next RSpec/ExampleLength -- composition pieces asserted together
      it 'composes NativeFeed and entry_resolution slots then clamps to the ceiling', :aggregate_failures do
        baseline = described_class.baseline_request_budget_for(config)
        native_slots = Html2rss::AutoSource::Scraper::NativeFeed.request_slots
        fr_opts = Html2rss::AutoSource::EntryResolution::Options.from_auto_source(config.auto_source)
        fr_slots = Html2rss::AutoSource::EntryResolution.request_slots_for(config.auto_source)

        expect(native_slots).to eq(1)
        expect(fr_opts.max_probes).to eq(5)
        expect(fr_slots).to eq(fr_opts.max_probes)
        expect(baseline).to be >= (1 + native_slots + fr_slots)
        expect(runtime_policy.max_requests).to eq(request_ceiling)
        expect(runtime_policy.max_redirects).to eq(8)
      end
    end

    context 'when meta_oembed is toggled and max_requests is omitted' do
      let(:config) { Html2rss::Config.from_hash(raw_config) }
      let(:without_oembed) do
        scrapers = raw_config[:auto_source].fetch(:scraper).merge(meta_oembed: { enabled: false })
        Html2rss::Config.from_hash(raw_config.merge(auto_source: raw_config[:auto_source].merge(scraper: scrapers)))
      end

      it 'grows the raw baseline by exactly one slot and keeps the effective clamp', :aggregate_failures do
        with = described_class.baseline_request_budget_for(config)
        without = described_class.baseline_request_budget_for(without_oembed)

        expect(with - without).to eq(1)
        expect(described_class.from_config(without_oembed).max_requests).to eq(request_ceiling)
        expect(runtime_policy.max_requests).to eq(request_ceiling)
      end
    end

    context 'when strategy is auto and max_requests is omitted' do
      let(:config) { Html2rss::Config.from_hash(raw_config.merge(strategy: :auto)) }

      it 'includes auto fallback retry slots but still clamps to the policy ceiling', :aggregate_failures do
        baseline = described_class.baseline_request_budget_for(config)
        expected_retry_budget = Html2rss::FeedPipeline::AutoStrategy::CHAIN.size - 1

        expect(baseline).to be >= (1 + expected_retry_budget)
        expect(runtime_policy.max_requests).to eq(request_ceiling)
        expect(runtime_policy.max_redirects).to eq(8)
      end
    end

    context 'when strategy is non-auto and max_requests is omitted' do
      let(:config) { Html2rss::Config.from_hash(raw_config.merge(strategy: :default)) }

      it 'keeps non-auto baselines under the same policy ceiling' do
        expect(runtime_policy.max_requests).to eq(request_ceiling)
      end
    end

    context 'when pagination strategy omits max_pages' do
      let(:config) do
        Html2rss::Config.from_hash(
          raw_config.merge(
            strategy: :default,
            selectors: raw_config[:selectors].merge(
              items: { selector: 'article', pagination: { strategy: 'url_template' } }
            )
          )
        )
      end

      it 'reserves request budget using default max_pages of 5 (clamped to ceiling)' do
        # 1 initial + (5-1) pagination + scrapers + entry_resolution → ceiling
        expect(runtime_policy.max_requests).to eq(request_ceiling)
      end
    end

    context 'when strategy is auto and max_requests is explicitly configured' do
      let(:config) do
        Html2rss::Config.from_hash(
          raw_config.merge(strategy: :auto, request: raw_config[:request].merge(max_requests: 2))
        )
      end

      it 'preserves the explicit request ceiling' do
        expect(runtime_policy.max_requests).to eq(2)
      end
    end

    context 'when total_timeout_seconds is configured' do
      let(:config) { Html2rss::Config.from_hash(raw_config.merge(request: raw_config[:request].merge(total_timeout_seconds: 42))) }

      it 'passes the timeout to the policy' do
        expect(runtime_policy.total_timeout_seconds).to eq(42)
      end
    end
  end
end
