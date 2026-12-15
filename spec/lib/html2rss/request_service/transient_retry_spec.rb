# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::RequestService::TransientRetry do
  describe '.status?' do
    it 'retries 408, 429 and every 5xx', :aggregate_failures do
      [408, 429, 500, 502, 503, 504, 599].each { |status| expect(described_class.status?(status)).to be(true) }
    end

    it 'never retries success, redirects or other 4xx', :aggregate_failures do
      [200, 304, 400, 401, 403, 404, 410, 499, 600].each do |status|
        expect(described_class.status?(status)).to be(false)
      end
    end
  end

  describe '.wait_seconds' do
    let(:now) { Time.utc(2026, 1, 1, 12, 0, 0) }

    it 'backs off 1s doubling without Retry-After' do
      expect((0..2).map { |retry_number| described_class.wait_seconds(retry_number, nil, now:) }).to eq([1.0, 2.0, 4.0])
    end

    it 'waits max(backoff, Retry-After) for delta-seconds', :aggregate_failures do
      expect(described_class.wait_seconds(0, '5', now:)).to eq(5.0)
      expect(described_class.wait_seconds(2, '3', now:)).to eq(4.0)
      expect(described_class.wait_seconds(0, ' 7 ', now:)).to eq(7.0)
    end

    it 'waits until an HTTP-date Retry-After', :aggregate_failures do
      expect(described_class.wait_seconds(0, (now + 12).httpdate, now:)).to eq(12.0)
      expect(described_class.wait_seconds(1, (now - 30).httpdate, now:)).to eq(2.0)
    end

    it 'caps the wait at 60 seconds', :aggregate_failures do
      expect(described_class.wait_seconds(0, '3600', now:)).to eq(60.0)
      expect(described_class.wait_seconds(0, (now + 3600).httpdate, now:)).to eq(60.0)
      expect(described_class.wait_seconds(0, '60', now:)).to eq(60.0)
    end

    it 'falls back to backoff for a malformed or negative Retry-After', :aggregate_failures do
      %w[soon -5 0x10 1.5].push('').each { |value| expect(described_class.wait_seconds(0, value, now:)).to eq(1.0) }
    end
  end

  describe '#call' do
    subject(:retry_loop) { described_class.new(remaining: -> { 15.0 }, sleeper: ->(seconds) { sleeps << seconds }) }

    let(:sleeps) { [] }

    it 'retries a connection reset and an incomplete body', :aggregate_failures do
      ok = instance_double(HTTPX::Response, status: 200)
      outcomes = [Errno::ECONNRESET.new, EOFError.new('descriptor closed'), ok]

      expect(retry_loop.call { (outcome = outcomes.shift).is_a?(Exception) ? raise(outcome) : outcome }).to be(ok)
      expect(sleeps).to eq([1.0, 2.0])
    end

    it 'never retries connect errors', :aggregate_failures do
      [Errno::ECONNREFUSED.new, HTTPX::ConnectionError.new('refused'), HTTPX::ResolveError.new('nxdomain'),
       SocketError.new('getaddrinfo')].each do |error|
        expect { retry_loop.call { raise error } }.to raise_error(error)
      end
      expect(sleeps).to be_empty
    end

    it 'retries a timeout at once and raises the last one after 3 retries', :aggregate_failures do
      calls = 0
      timeout = HTTPX::TimeoutError.new({ request_timeout: 5 }, 'timed out')

      expect { retry_loop.call { (calls += 1) && raise(timeout) } }.to raise_error(timeout)
      expect([calls, sleeps]).to eq([4, []])
    end
  end
end
