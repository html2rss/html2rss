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
      waits = (0..2).map { |retry_number| described_class.wait_seconds(retry_number, nil, now:) }

      expect(waits).to eql([1.0, 2.0, 4.0])
    end

    it 'waits max(backoff, Retry-After) for delta-seconds', :aggregate_failures do
      expect(described_class.wait_seconds(0, '5', now:)).to be(5.0)
      expect(described_class.wait_seconds(2, '3', now:)).to be(4.0)
      expect(described_class.wait_seconds(0, ' 7 ', now:)).to be(7.0)
    end

    it 'measures an HTTP-date Retry-After from the current time by default' do
      expect(described_class.wait_seconds(0, (Time.now + 30).httpdate)).to be_between(28.0, 30.0)
    end

    it 'waits until an HTTP-date Retry-After', :aggregate_failures do
      expect(described_class.wait_seconds(0, (now + 12).httpdate, now:)).to be(12.0)
      expect(described_class.wait_seconds(1, (now - 30).httpdate, now:)).to be(2.0)
    end

    it 'caps the wait at 60 seconds', :aggregate_failures do
      expect(described_class.wait_seconds(0, '3600', now:)).to be(60.0)
      expect(described_class.wait_seconds(0, (now + 3600).httpdate, now:)).to be(60.0)
      expect(described_class.wait_seconds(0, '60', now:)).to be(60.0)
    end

    it 'falls back to backoff for a malformed or negative Retry-After', :aggregate_failures do
      %w[soon a -5 0x10 1.5].push('').each { |value| expect(described_class.wait_seconds(0, value, now:)).to be(1.0) }
    end
  end

  describe '#call' do
    subject(:retry_loop) do
      described_class.new(remaining: -> { remaining }, sleeper: lambda { |seconds|
        sleeps << seconds
      })
    end

    let(:remaining) { 15.0 }
    let(:sleeps) { [] }
    let(:unavailable) { instance_double(HTTPX::Response, status: 503, headers: {}) }

    it 'returns a non-transient response at once', :aggregate_failures do
      [200, 404].each do |status|
        response = instance_double(HTTPX::Response, status:)
        expect(retry_loop.call { response }).to be(response)
      end
      expect(sleeps).to be_empty
    end

    it 'returns the last transient response after 3 retries with doubling waits', :aggregate_failures do
      calls = 0

      expect(retry_loop.call { (calls += 1) && unavailable }).to be(unavailable)
      expect([calls, sleeps]).to eq([4, [1.0, 2.0, 4.0]])
    end

    it 'waits as long as the Retry-After header asks' do
      limited = instance_double(HTTPX::Response, status: 429, headers: { 'retry-after' => '5' })
      outcomes = [limited, instance_double(HTTPX::Response, status: 200)]

      expect { retry_loop.call { outcomes.shift } }.to change { sleeps }.to([5.0])
    end

    context 'when the wait does not fit the remaining deadline' do
      let(:remaining) { 1.9994 }

      it 'raises RetryDeadlineExceeded for a status once the wait passes it', :aggregate_failures do
        expect { retry_loop.call { unavailable } }.to raise_error(
          Html2rss::RequestService::RetryDeadlineExceeded,
          'HTTP 503 needs a 2.0s wait before retrying; 1.999s of the request deadline left'
        ) { |error| expect([error.status, error.wait_seconds]).to eq([503, 2.0]) }
        expect(sleeps).to eq([1.0])
      end

      it 'refuses a wait that would use up exactly the time left', :aggregate_failures do
        exact = described_class.new(remaining: -> { 1.0 }, sleeper: ->(seconds) { sleeps << seconds })

        expect { exact.call { unavailable } }.to raise_error(Html2rss::RequestService::RetryDeadlineExceeded)
        expect(sleeps).to be_empty
      end

      it 'names the transport error it would retry', :aggregate_failures do
        expect { retry_loop.call { raise Errno::ECONNRESET } }.to raise_error(
          Html2rss::RequestService::RetryDeadlineExceeded, /\AErrno::ECONNRESET needs a 2.0s wait/
        ) { |error| expect(error.status).to be_nil }
      end
    end

    it 'retries a timeout subclass at once while the deadline has time left' do
      timeout = HTTPX::ReadTimeoutError.new(nil, 5, 'read timed out')
      outcomes = [timeout, instance_double(HTTPX::Response, status: 200)]

      expect { retry_loop.call { (o = outcomes.shift).is_a?(Exception) ? raise(o) : o } }.not_to(change { sleeps })
    end

    it 'raises the deadline timeout instead of retrying a timeout when no time is left' do
      spent = described_class.new(remaining: -> { raise Html2rss::RequestService::RequestTimedOut, 'spent' },
                                  sleeper: ->(_seconds) {})
      timeout = HTTPX::TimeoutError.new({ request_timeout: 5 }, 'timed out')

      expect { spent.call { raise timeout } }.to raise_error(Html2rss::RequestService::RequestTimedOut, 'spent')
    end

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
