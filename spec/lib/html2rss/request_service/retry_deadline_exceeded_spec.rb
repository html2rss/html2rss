# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::RequestService::RetryDeadlineExceeded do
  it 'is a timeout carrying the status and the wait it needed', :aggregate_failures do
    error = described_class.new('no room', wait_seconds: 20.0, status: 503)

    expect(error).to be_a(Html2rss::RequestService::RequestTimedOut)
    expect([error.message, error.kind, error.status, error.wait_seconds]).to eq(['no room', :timeout, 503, 20.0])
    expect(error.diagnostics).to eq(status: 503, retry_wait_seconds: 20.0)
  end

  it 'keeps the attempt diagnostics every Html2rss::Error carries' do
    error = described_class.new('no room', wait_seconds: 1.0)
    error.attempts = [{ strategy: :default }]

    expect(error.diagnostics).to eq(strategy_attempts: [{ strategy: :default }], retry_wait_seconds: 1.0)
  end
end
