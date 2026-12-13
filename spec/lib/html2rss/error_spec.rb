# frozen_string_literal: true

require 'nokogiri'

# Mutant binds examples from the first constant of each top-level describe.
# rubocop:disable-next RSpec/MultipleDescribes
RSpec.describe Html2rss::Error do
  it { expect(described_class).to be < StandardError }

  it 'exposes mutable attempts and transport_meta for AutoStrategy', :aggregate_failures do
    error = described_class.new('boom')
    error.attempts = [{ strategy: :default, items_count: nil, error_class: 'RuntimeError' }]
    error.transport_meta = { 'request_id' => 'req-1' }

    expect(error.attempts.first[:strategy]).to eq(:default)
    expect(error.transport_meta).to eq('request_id' => 'req-1')
  end

  it 'has no timeout phase or surface category by default', :aggregate_failures do
    error = described_class.new('boom')

    expect(error.timeout_phase).to be_nil
    expect(error.surface_category).to be_nil
  end

  it 'omits empty diagnostics' do
    expect(described_class.diagnostics_from_attempts(nil)).to eq({})
  end

  describe '#diagnostics' do
    let(:attempts) do
      [
        { strategy: :default, items_count: 0, error_class: nil },
        {
          strategy: :botasaurus,
          items_count: nil,
          error_class: 'Html2rss::RequestService::RequestTimedOut',
          transport_meta: {
            request_id: 'req-2',
            strategy_used: 'botasaurus',
            render_ms: 1200,
            error_category: 'timeout',
            timeout_phase: 'work'
          }
        }
      ]
    end

    # rubocop:disable-next RSpec/ExampleLength -- diagnostics field assertions stay in one example
    it 'builds strategy_attempts and transport fields from attempts', :aggregate_failures do
      error = described_class.new('boom')
      error.attempts = attempts

      expect(error.diagnostics).to eq(
        strategy_attempts: attempts,
        request_id: 'req-2',
        strategy_used: 'botasaurus',
        render_ms: 1200,
        error_category: 'timeout',
        timeout_phase: 'work'
      )
    end

    # rubocop:disable-next RSpec/ExampleLength -- direct transport_meta merge assertions
    it 'merges direct transport_meta when attempts omit telemetry', :aggregate_failures do
      error = described_class.new('boom')
      error.attempts = [{ strategy: :default, items_count: 0, error_class: nil }]
      error.transport_meta = { 'request_id' => 'req-direct', strategy_used: 'default' }

      expect(error.diagnostics).to include(
        strategy_attempts: error.attempts,
        request_id: 'req-direct',
        strategy_used: 'default'
      )
    end

    it 'prefers attempt transport_meta timeout_phase over RequestTimedOut#timeout_phase', :aggregate_failures do
      timed_out = Html2rss::RequestService::RequestTimedOut.new('timed out', timeout_phase: 'boot')
      timed_out.attempts = attempts

      expect(timed_out.diagnostics[:timeout_phase]).to eq('work')
    end

    it 'falls back to RequestTimedOut#timeout_phase when transport_meta omits it', :aggregate_failures do
      timed_out = Html2rss::RequestService::RequestTimedOut.new('timed out', timeout_phase: 'queue')
      timed_out.attempts = [{ strategy: :default, items_count: nil, error_class: timed_out.class.name }]

      expect(timed_out.diagnostics).to include(timeout_phase: 'queue')
    end

    it 'includes surface_category from NoItemsError', :aggregate_failures do
      error = Html2rss::NoItemsError.new(attempts:, surface_category: :app_shell)

      expect(error.diagnostics).to include(surface_category: :app_shell, strategy_attempts: attempts)
    end

    it 'reads a string-keyed transport_meta from an attempt' do
      error = described_class.new('boom')
      error.attempts = [{ 'transport_meta' => { request_id: 'req-string' } }]

      expect(error.diagnostics[:request_id]).to eq('req-string')
    end

    it 'keeps an earlier attempt transport_meta when a later attempt has none' do
      error = described_class.new('boom')
      error.attempts = [{ transport_meta: { request_id: 'req-first' } }, { strategy: :botasaurus }]

      expect(error.diagnostics[:request_id]).to eq('req-first')
    end
  end
end

RSpec.describe Html2rss::NoItemsError do
  let(:attempts) { [{ strategy: :default, items_count: 0, error_class: nil }] }

  it 'summarizes item counts and error classes', :aggregate_failures do
    attempts = [{ strategy: :default, items_count: 4 }, { strategy: :browser, error_class: 'RuntimeError' }]
    message = described_class.new(attempts:).message
    expect(message).to include('default (4 items), browser (RuntimeError error). ')
    expect(message).to end_with('Try a more specific listing URL or provide explicit selectors.')
  end

  it 'summarizes an attempt that omits count, class, and strategy' do
    message = described_class.new(attempts: [{}]).message

    expect(message).to include('( error)')
  end

  it 'adds dom_outline to its diagnostics only when it has one', :aggregate_failures do
    outline = [{ selector: 'div.entry-header', count: 4 }]

    expect(described_class.new(attempts:, dom_outline: outline).diagnostics).to include(dom_outline: outline)
    expect(described_class.new(attempts:).diagnostics).not_to have_key(:dom_outline)
  end

  it 'appends given guidance after a space' do
    error = described_class.new(attempts:, guidance: 'Use a listing URL.')

    expect(error.message).to end_with('selectors. Use a listing URL.')
  end

  it 'keeps an explicit message and every given attribute', :aggregate_failures do
    outline = [{ selector: 'li', count: 3 }]
    error = described_class.new('No scrapers found', attempts:, surface_category: :app_shell, dom_outline: outline)

    expect(error).to have_attributes(message: 'No scrapers found', attempts:, surface_category: :app_shell,
                                     dom_outline: outline, kind: :empty)
  end

  it 'defaults to no attempts, no surface and no outline', :aggregate_failures do
    error = described_class.new

    expect(error).to have_attributes(attempts: [], surface_category: nil, dom_outline: [])
    expect(error.message).to start_with('No feed items extracted after auto fallback across strategies: . ')
  end
end
