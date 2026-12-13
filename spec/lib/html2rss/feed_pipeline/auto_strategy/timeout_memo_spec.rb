# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::FeedPipeline::AutoStrategy::TimeoutMemo do
  subject(:memo) { described_class.new }

  let(:clock) { { now: 100.0 } }
  let(:policy) { Html2rss::RequestService::Policy.default }
  let(:url) { 'https://example.com/news' }
  let(:key) { [url, policy.cache_key, policy.attempt_timeout_seconds] }
  let(:expiries) { memo.instance_variable_get(:@expiries) }

  before do
    allow(Process).to receive(:clock_gettime).and_call_original
    allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { clock[:now] }
  end

  describe '#recent?' do
    it 'is false for an unrecorded URL' do
      expect(memo.recent?(url:, policy:)).to be false
    end

    it 'stays true until the ttl elapses and turns false at the exact expiry instant', :aggregate_failures do
      memo.record(url:, policy:)

      clock[:now] = 100.0 + described_class::TTL_SECONDS - 0.001
      expect(memo.recent?(url:, policy:)).to be true

      clock[:now] = 100.0 + described_class::TTL_SECONDS
      expect(memo.recent?(url:, policy:)).to be false
    end

    it 'keys by URL, not host' do
      memo.record(url:, policy:)

      expect(memo.recent?(url: 'https://example.com/other', policy:)).to be false
    end

    it 'keys by the attempt timeout ceiling' do
      memo.record(url:, policy:)

      expect(memo.recent?(url:, policy: Html2rss::RequestService::Policy.new(read_timeout_seconds: 60))).to be false
    end

    it 'keys by the policy cache key', :aggregate_failures do
      memo.record(url:, policy:)

      expect(memo.recent?(url:, policy: Html2rss::RequestService::Policy.new(max_redirects: 1))).to be false
      expect(memo.recent?(url:, policy: Html2rss::RequestService::Policy.new)).to be true
    end

    it 'drops every expired entry on read' do
      memo.record(url: 'https://example.com/old', policy:)
      memo.record(url:, policy:)
      clock[:now] = 101.0 + described_class::TTL_SECONDS
      memo.recent?(url: 'https://example.com/other', policy:)

      expect(expiries).to be_empty
    end

    # rubocop:disable-next RSpec/ExampleLength -- two recordings at different times
    it 'drops the expired oldest entry and keeps a live newer one', :aggregate_failures do
      memo.record(url: 'https://example.com/old', policy:)
      clock[:now] = 200.0
      memo.record(url:, policy:)
      clock[:now] = 100.0 + described_class::TTL_SECONDS

      expect(memo.recent?(url: 'https://example.com/old', policy:)).to be false
      expect(memo.recent?(url:, policy:)).to be true
    end
  end

  describe '#record' do
    it 'stores the expiry at now plus described_class::TTL_SECONDS under the URL and policy cache key' do
      memo.record(url:, policy:)

      expect(expiries).to eq(key => 100.0 + described_class::TTL_SECONDS)
    end

    it 'refreshes the expiry of a URL recorded again' do
      memo.record(url:, policy:)
      clock[:now] = 200.0
      memo.record(url:, policy:)

      expect(expiries).to eq(key => 200.0 + described_class::TTL_SECONDS)
    end

    it 'drops expired entries before storing' do
      memo.record(url: 'https://example.com/old', policy:)
      clock[:now] += described_class::TTL_SECONDS
      memo.record(url:, policy:)

      expect(expiries.keys).to eq([key])
    end

    it 'keeps at most MAX_ENTRIES and drops the oldest first', :aggregate_failures do
      stub_const("#{described_class}::MAX_ENTRIES", 2)
      %w[a b c].each { |path| memo.record(url: "https://example.com/#{path}", policy:) }

      expect(expiries.size).to eq(2)
      expect(memo.recent?(url: 'https://example.com/a', policy:)).to be false
      expect(memo.recent?(url: 'https://example.com/c', policy:)).to be true
    end

    it 'keeps a full memo below the cap when a URL is recorded again' do
      stub_const("#{described_class}::MAX_ENTRIES", 2)
      %w[a b b].each { |path| memo.record(url: "https://example.com/#{path}", policy:) }

      expect(memo.recent?(url: 'https://example.com/a', policy:)).to be true
    end
  end

  describe '#forget' do
    it 'drops only the given URL', :aggregate_failures do
      memo.record(url:, policy:)
      memo.record(url: 'https://example.com/other', policy:)
      memo.forget(url:, policy:)

      expect(memo.recent?(url:, policy:)).to be false
      expect(memo.recent?(url: 'https://example.com/other', policy:)).to be true
    end
  end

  describe '#clear' do
    it 'forgets every URL' do
      memo.record(url:, policy:)
      memo.clear

      expect(expiries).to be_empty
    end
  end
end
