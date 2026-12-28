# frozen_string_literal: true

require 'spec_helper'
require 'climate_control'
require 'yaml'

# rubocop:disable-next RSpec/MultipleMemoizedHelpers, RSpec/ExampleLength
RSpec.describe Html2rss::RequestService::BotasaurusStrategy do
  subject(:execute) { described_class.new(ctx).execute }

  let(:policy) do
    instance_double(
      Html2rss::RequestService::Policy,
      total_timeout_seconds: 30,
      connect_timeout_seconds: 10,
      read_timeout_seconds: 30,
      max_decompressed_bytes_for: 700_000,
      validate_request!: nil,
      validate_redirect!: nil,
      enforce_public_network!: nil
    )
  end
  let(:budget) do
    instance_double(
      Html2rss::RequestService::Budget,
      consume!: nil,
      remaining_timeout_seconds: 30.0,
      effective_timeout_seconds: 30.0,
      elapsed_seconds: 0.0
    )
  end
  let(:request_config) { {} }
  let(:ctx) { Html2rss::RequestService::Context.new(url: 'https://example.com', request: request_config, policy:, budget:) }
  let(:response_status) { 200 }
  let(:response_payload) { base_payload }
  let(:raw_response_body) { JSON.generate(response_payload) }
  let(:captured_post_args) { [] }
  let(:base_payload) do
    {
      url: 'https://redacted.example/path',
      final_url: 'https://redacted.example/path/',
      status_code: 200,
      headers: { 'content-type' => 'text/html' },
      html: '<html><body>ok</body></html>',
      metadata_error: nil,
      xhr_responses: [],
      diagnostics: {
        request_id: 'request-id',
        attempts: 2,
        strategy_used: 'google_get_bypass',
        render_ms: 5000,
        execution_tier: 'browser_driver',
        challenge: { blocked: false, detected: false, marker: nil }
      }
    }
  end
  let(:sanitized_sample_payload) do
    {
      'url' => 'https://redacted.example/path',
      'final_url' => 'https://redacted.example/technology/',
      'status_code' => 200,
      'headers' => { 'content-type' => 'text/html' },
      'html' => '<html>redacted</html>',
      'metadata_error' => nil,
      'xhr_responses' => [],
      'diagnostics' => {
        'request_id' => '8d78d630-280c-407f-9884-d71f3c092956',
        'attempts' => 2,
        'strategy_used' => 'google_get_bypass',
        'render_ms' => 8074,
        'execution_tier' => 'browser_driver',
        'challenge' => { 'blocked' => false, 'detected' => false, 'marker' => nil }
      }
    }
  end

  before do
    stub_request(:post, 'http://localhost:4010/scrape')
      .with do |req|
        captured_post_args << ['/scrape', req.body, req.headers]
        true
      end
      .to_return(
        status: ->(_) { response_status },
        body: ->(_) { raw_response_body },
        headers: { 'Content-Type' => 'application/json' }
      )
  end

  around do |example|
    ClimateControl.modify(BOTASAURUS_SCRAPER_URL: 'http://localhost:4010') { example.run }
  end

  describe 'caller credentials' do
    let(:request_config) do
      { botasaurus: { cookies: { 'session' => 'secret' }, headers: { 'X-Api-Key' => 'secret' } } }
    end
    let(:target) { 'https://example.com' }
    let(:ctx) do
      Html2rss::RequestService::Context.new(
        url: target, credential_origin: 'https://example.com', request: request_config,
        headers: { 'Authorization' => 'Bearer secret', 'Cookie' => 'sid=secret' }, policy:, budget:
      )
    end
    let(:sent) { JSON.parse(captured_post_args.first[1]) }

    it 'sends them to the configured origin', :aggregate_failures do
      execute

      expect(sent['headers']).to include('Authorization' => 'Bearer secret', 'X-Api-Key' => 'secret')
      expect(sent['cookies']).to eq('session' => 'secret')
    end

    context 'when the target is another origin (a followed meta refresh)' do
      let(:target) { 'https://hostile.example.net/x' }

      it 'sends no caller headers, configured headers or cookies', :aggregate_failures do
        execute

        expect(sent.fetch('headers', {}).keys.map(&:downcase)).not_to include('authorization', 'cookie', 'x-api-key')
        expect(sent).not_to have_key('cookies')
      end
    end
  end

  describe 'request contract' do
    it 'posts the target URL and validates request policy', :aggregate_failures do
      execute

      expect(budget).to have_received(:consume!)
      expect(policy).to have_received(:validate_request!).with(
        url: ctx.url,
        origin_url: ctx.origin_url,
        relation: :initial,
        advertisement: nil
      )
      path, body, headers = captured_post_args.first
      expect(path).to eq('/scrape')
      expect(headers).to include('Content-Type' => 'application/json')
      expect(headers).to have_key(described_class::REQUEST_ID_HEADER)
      expect(JSON.parse(body)).to eq('url' => 'https://example.com/')
    end

    context 'when request includes optional botasaurus fields and headers' do
      let(:ctx) do
        Html2rss::RequestService::Context.new(
          url: 'https://example.com',
          headers: { 'Accept-Language' => 'en-US,en;q=0.9', 'X-Context-Header' => 'BaseVal' },
          request: request_config,
          policy:,
          budget:
        )
      end
      let(:request_config) do
        {
          botasaurus: {
            execution_mode: 'request',
            navigation_mode: 'google_get_bypass',
            max_retries: 3,
            wait_for_selector: 'h1',
            wait_timeout_seconds: 15,
            scroll: true,
            block_images: true,
            block_images_and_css: false,
            block_trackers: true,
            wait_for_complete_page_load: true,
            headless: true,
            proxy: 'http://proxy.local:8080',
            user_agent: 'Agent/1.0',
            window_size: { width: 1920, height: 1080 },
            lang: 'en-US',
            caller: 'create',
            cookies: { 'session' => 'test-session-token' },
            headers: { 'X-Override' => 'Overridden' },
            ignored_key: 'drop-me'
          }
        }
      end

      it 'forwards allowlisted fields, merged headers, cookies, and drops unknown keys', :aggregate_failures do
        execute

        payload = JSON.parse(captured_post_args.first.fetch(1))
        expect(payload).to include(
          'execution_mode' => 'request',
          'navigation_mode' => 'google_get_bypass',
          'max_retries' => 3,
          'wait_for_selector' => 'h1',
          'wait_timeout_seconds' => 15,
          'scroll' => true,
          'block_images' => true,
          'block_images_and_css' => false,
          'block_trackers' => true,
          'wait_for_complete_page_load' => true,
          'headless' => true,
          'proxy' => 'http://proxy.local:8080',
          'user_agent' => 'Agent/1.0',
          'window_size' => { 'width' => 1920, 'height' => 1080 },
          'lang' => 'en-US',
          'caller' => 'create',
          'cookies' => { 'session' => 'test-session-token' },
          'headers' => {
            'Accept-Language' => 'en-US,en;q=0.9',
            'X-Context-Header' => 'BaseVal',
            'X-Override' => 'Overridden'
          }
        )
        expect(payload).not_to have_key('ignored_key')
      end
    end

    context 'when feed budget exceeds the scrape-api transport cap' do
      before do
        allow(budget).to receive(:effective_timeout_seconds).and_return(60.0)
        allow(policy).to receive(:read_timeout_seconds).and_return(10)
      end

      it 'does not cap the scrape-api hop at the target-site read timeout' do
        allow(HTTPX).to receive(:with).and_call_original
        execute

        cap = Html2rss::RequestService::BotasaurusContract::SCRAPE_TIMEOUT_SECONDS +
              Html2rss::RequestService::BotasaurusContract::TRANSPORT_BUFFER_SECONDS
        expect(HTTPX).to have_received(:with).with(
          hash_including(
            timeout: hash_including(
              operation_timeout: cap.to_f,
              read_timeout: cap.to_f,
              request_timeout: cap.to_f,
              total_request_timeout: cap.to_f
            )
          )
        )
      end
    end
  end

  describe 'transport headers' do
    let(:repo_root) { File.expand_path('../../../..', __dir__) }
    let(:openapi_fixture) { File.expand_path('spec/fixtures/botasaurus/openapi.yaml', repo_root) }

    it 'sets client headers on HTTPX.with', :aggregate_failures do
      allow(HTTPX).to receive(:with).and_call_original
      execute

      expect(HTTPX).to have_received(:with).with(
        hash_including(
          headers: {
            'User-Agent' => Html2rss::RequestService::DEFAULT_USER_AGENT,
            'Accept' => described_class::TRANSPORT_ACCEPT,
            'Accept-Encoding' => described_class::TRANSPORT_ENCODING
          }
        )
      )
    end

    it 'sends Content-Type and X-Request-Id on POST', :aggregate_failures do
      allow(SecureRandom).to receive(:uuid).and_return('stubbed-request-id')

      execute

      _, _, headers = captured_post_args.first
      expect(headers).to include(
        'Content-Type' => 'application/json',
        described_class::REQUEST_ID_HEADER => 'stubbed-request-id'
      )
    end

    it 'generates a fresh X-Request-Id per strategy instance', :aggregate_failures do
      described_class.new(ctx).execute
      first_id = captured_post_args.first.fetch(2).fetch(described_class::REQUEST_ID_HEADER)

      described_class.new(ctx).execute
      second_id = captured_post_args.last.fetch(2).fetch(described_class::REQUEST_ID_HEADER)

      expect(first_id).not_to eq(second_id)
    end

    it 'forwards ctx.headers only in the JSON body, not on the transport hop', :aggregate_failures do
      ctx_with_headers = Html2rss::RequestService::Context.new(
        url: 'https://example.com',
        headers: { 'Accept-Language' => 'en-US' },
        request: request_config,
        policy:,
        budget:
      )
      described_class.new(ctx_with_headers).execute

      _, body, transport_headers = captured_post_args.first
      expect(transport_headers.keys).not_to include('Accept-Language')
      expect(JSON.parse(body).fetch('headers')).to include('Accept-Language' => 'en-US')
    end

    it 'locks REQUEST_ID_HEADER to OpenAPI POST /scrape header parameter name' do
      openapi = YAML.load_file(openapi_fixture)
      parameters = openapi.dig('paths', '/scrape', 'post', 'parameters') || []
      header_param = parameters.find { |param| param['in'] == 'header' }

      skip 'OpenAPI lacks X-Request-Id header param; sync fixture after scrape-api Phase 1' unless header_param

      expect(described_class::REQUEST_ID_HEADER).to eq(header_param.fetch('name'))
    end
  end

  describe 'caller request ID' do
    let(:ctx) do
      Html2rss::RequestService::Context.new(url: 'https://example.com', request: request_config, policy:, budget:,
                                            request_id: 'web-1a2b')
    end
    let(:sent_ids) { captured_post_args.map { |args| args.fetch(2).fetch(described_class::REQUEST_ID_HEADER) } }

    before do
      stub_request(:post, 'http://localhost:4010/scrape').to_return do |req|
        captured_post_args << ['/scrape', req.body, req.headers]
        echoed = response_payload.merge(diagnostics: { request_id: req.headers.fetch('X-Request-Id') })
        { status: response_status, body: JSON.generate(echoed), headers: { 'Content-Type' => 'application/json' } }
      end
    end

    it 'sends it with a random suffix and reads the same ID back from diagnostics', :aggregate_failures do
      response = execute

      expect(sent_ids.first).to match(/\Aweb-1a2b\.[0-9a-f]{8}\z/)
      expect(response.transport_meta['request_id']).to eq(sent_ids.first)
    end

    it 'sends a different ID on each POST of the session', :aggregate_failures do
      described_class.new(ctx).execute
      described_class.new(ctx.follow_up(url: 'https://example.com/page/2', relation: :pagination)).execute

      expect(sent_ids).to all(start_with('web-1a2b.'))
      expect(sent_ids.uniq.size).to eq(2)
    end

    context 'when the scraper timed out the previous POST' do
      let(:response_status) { 504 }
      let(:response_payload) { { url: 'https://example.com', error: 'timed out', error_category: 'timeout' } }

      before { allow(Html2rss::Log).to receive(:event).and_call_original }

      it 'does not reuse that ID, and logs the caller ID beside the sent one', :aggregate_failures do
        2.times { expect { described_class.new(ctx).execute }.to raise_error(Html2rss::RequestService::RequestTimedOut) }

        expect(sent_ids).to all(start_with('web-1a2b.'))
        expect(sent_ids.uniq.size).to eq(2)
        expect(Html2rss::Log).to have_received(:event)
          .with(:debug, 'botasaurus.scrape_request', request_id: 'web-1a2b', scraper_request_id: sent_ids.first)
        expect(Html2rss::Log).to have_received(:event).with(
          :info, 'request_service.timeout',
          hash_including(request_id: 'web-1a2b', scraper_request_id: sent_ids.last)
        )
      end
    end

    it 'logs only the caller ID when the budget runs out before any POST', :aggregate_failures do
      allow(budget).to receive(:effective_timeout_seconds).and_raise(Html2rss::RequestService::RequestTimedOut)
      allow(Html2rss::Log).to receive(:event).and_call_original
      expect { execute }.to raise_error(Html2rss::RequestService::RequestTimedOut)

      expect(Html2rss::Log).to have_received(:event).with(:info, 'request_service.timeout', any_args) do |*, **fields|
        expect(fields).to include(request_id: 'web-1a2b')
        expect(fields).not_to have_key(:scraper_request_id)
      end
    end

    it 'sends a plain UUID when the caller request ID is invalid' do
      invalid = Html2rss::RequestService::Context.new(url: 'https://example.com', request: request_config, policy:,
                                                      budget:, request_id: 'web..1')
      described_class.new(invalid).execute

      expect(captured_post_args.first.fetch(2).fetch(described_class::REQUEST_ID_HEADER))
        .to match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/)
    end
  end

  describe 'response mapping' do
    it 'maps upstream payload to response object', :aggregate_failures do
      result = execute

      expect(result).to be_a(Html2rss::RequestService::Response)
      expect(result.url.to_s).to eq('https://redacted.example/path/')
      expect(result.status).to eq(200)
      expect(result.headers.fetch('content-type')).to include('text/html')
      expect(result.body).to include('ok')
      expect(result.captured_responses).to eq([])
      expect(result.transport_meta).to eq(
        'request_id' => 'request-id',
        'strategy_used' => 'google_get_bypass',
        'render_ms' => 5000,
        'attempts' => 2,
        'execution_tier' => 'browser_driver',
        'challenge' => { 'blocked' => false, 'detected' => false }
      )
      expect(result.transport_meta).to be_frozen
    end

    context 'when upstream includes xhr_responses' do
      let(:response_payload) do
        base_payload.merge(
          xhr_responses: [
            {
              'url' => 'https://api.example/articles?token=secret',
              'body' => '[{"title":"One","url":"/one"}]',
              'headers' => { 'content-type' => 'application/json' },
              'status_code' => 200
            }
          ]
        )
      end

      it 'maps xhr_responses onto Response#captured_responses', :aggregate_failures do
        result = execute

        expect(result.captured_responses).to contain_exactly(
          a_hash_including(
            'url' => 'https://api.example/articles?token=secret',
            'body' => '[{"title":"One","url":"/one"}]',
            'status_code' => 200
          )
        )
      end
    end

    context 'when xhr_responses exceed the aggregate size cap' do
      let(:chunk) { 'y' * Html2rss::RequestService::BotasaurusContract::Success::MAX_XHR_BODY_BYTES }
      let(:response_payload) do
        base_payload.merge(
          xhr_responses: Array.new(5) do |index|
            { 'url' => "https://api.example/#{index}", 'body' => chunk, 'status_code' => 200 }
          end
        )
      end

      it 'drops overflow after the aggregate byte budget is exhausted', :aggregate_failures do
        result = execute

        expect(result.captured_responses.size).to eq(4)
        expect(result.captured_responses.map { _1.fetch('url') }).to eq(
          %w[https://api.example/0 https://api.example/1 https://api.example/2 https://api.example/3]
        )
      end
    end

    context 'when an individual xhr body exceeds the per-body size cap' do
      let(:oversized_body) { 'x' * (Html2rss::RequestService::BotasaurusContract::Success::MAX_XHR_BODY_BYTES + 1) }
      let(:response_payload) do
        base_payload.merge(
          xhr_responses: [
            { 'url' => 'https://api.example/a', 'body' => '{"ok":true}', 'status_code' => 200 },
            { 'url' => 'https://api.example/b', 'body' => oversized_body, 'status_code' => 200 }
          ]
        )
      end

      it 'drops oversize bodies and keeps in-budget captures', :aggregate_failures do
        result = execute

        expect(result.captured_responses.size).to eq(1)
        expect(result.captured_responses.first.fetch('url')).to eq('https://api.example/a')
      end
    end

    [204, 301].each do |document_status|
      context "when scrape envelope succeeds with document status_code #{document_status}" do
        let(:response_payload) { base_payload.merge(status_code: document_status) }

        it 'does not raise and maps Response#status from the document code', :aggregate_failures do
          result = execute

          expect(result.status).to eq(document_status)
          expect(result.body).to include('ok')
        end
      end
    end

    context 'when response omits headers and url metadata' do
      let(:response_payload) do
        {
          url: 'https://example.com/',
          final_url: nil,
          status_code: nil,
          headers: nil,
          html: '<html>fallback</html>',
          diagnostics: { request_id: 'req-fallback' }
        }
      end

      it 'keeps a nil document status, source url, and empty headers', :aggregate_failures do
        result = execute

        expect(result.status).to be_nil
        expect(result.url.to_s).to eq('https://example.com/')
        expect(policy).not_to have_received(:validate_redirect!)
        expect(result.headers).to eq({})
        expect(result.captured_responses).to eq([])
        expect(result.transport_meta).to include('request_id' => 'req-fallback')
      end
    end

    context 'with a deterministic sanitized contract sample' do
      let(:response_payload) do
        sanitized_sample_payload.merge('html' => 'x' * 562_671)
      end

      it 'preserves large rendered body and final URL from the sample envelope', :aggregate_failures do
        result = execute

        expect(result.url.to_s).to eq('https://redacted.example/technology/')
        expect(result.headers.fetch('content-type')).to include('text/html')
        expect(result.body.bytesize).to eq(562_671)
      end
    end
  end

  describe 'failure handling' do
    context 'when scrape envelope returns 422 naming window_size' do
      let(:response_status) { 422 }
      let(:response_payload) do
        {
          url: 'https://example.com/',
          error: 'window_size.width: Field required',
          error_category: 'validation',
          diagnostics: { request_id: 'req-422' }
        }
      end

      it 'raises BotasaurusServiceFailed naming window_size' do
        expect { execute }
          .to raise_error(
            Html2rss::RequestService::BotasaurusServiceFailed,
            /window_size/
          )
      end
    end

    context 'when scrape envelope returns 504 timeout' do
      let(:response_status) { 504 }
      let(:response_payload) do
        {
          url: 'https://example.com/',
          error: 'Scrape timed out after 20 seconds',
          error_category: 'timeout',
          diagnostics: { request_id: 'req-504' }
        }
      end

      it 'raises RequestTimedOut with envelope diagnostics' do
        expect { execute }
          .to raise_error(
            Html2rss::RequestService::RequestTimedOut,
            /error_category=timeout.*req-504/
          )
      end

      it 'leaves timeout_phase nil when diagnostics omit it', :aggregate_failures do
        expect { execute }.to raise_error(Html2rss::RequestService::RequestTimedOut) do |error|
          expect(error.timeout_phase).to be_nil
        end
      end

      it 'attaches transport_meta from the scrape error envelope', :aggregate_failures do
        expect { execute }.to raise_error(Html2rss::RequestService::RequestTimedOut) do |error|
          expect(error.transport_meta).to include(
            'request_id' => 'req-504',
            'error_category' => 'timeout'
          )
        end
      end
    end

    context 'when scrape envelope returns 504 with timeout_phase' do
      let(:response_status) { 504 }
      let(:response_payload) do
        {
          url: 'https://example.com/',
          error: 'Browser failed to start in time',
          error_category: 'timeout',
          diagnostics: { request_id: 'req-boot', timeout_phase: 'boot' }
        }
      end

      it 'raises RequestTimedOut carrying timeout_phase and failure_message', :aggregate_failures do
        expect { execute }.to raise_error(Html2rss::RequestService::RequestTimedOut) do |error|
          expect(error.timeout_phase).to eq('boot')
          expect(error.message).to include('timeout_phase=boot')
          expect(error.message).to include('req-boot')
          expect(error.transport_meta).to include(
            'request_id' => 'req-boot',
            'timeout_phase' => 'boot',
            'error_category' => 'timeout'
          )
        end
      end
    end

    context 'when upstream returns non-200 status with error details' do
      let(:response_status) { 502 }
      let(:response_payload) do
        {
          url: 'https://example.com/',
          error: 'navigation failed',
          error_category: 'navigation_error',
          diagnostics: { request_id: 'trace-123' }
        }
      end

      it 'raises BotasaurusServiceFailed with diagnostics' do
        expect { execute }
          .to raise_error(
            Html2rss::RequestService::BotasaurusServiceFailed,
            /status=502, error_category=navigation_error, error=navigation failed, request_id=trace-123/
          )
      end

      it 'attaches transport_meta including error_category', :aggregate_failures do
        expect { execute }.to raise_error(Html2rss::RequestService::BotasaurusServiceFailed) do |error|
          expect(error.transport_meta).to include(
            'request_id' => 'trace-123',
            'error_category' => 'navigation_error'
          )
        end
      end
    end

    context 'when success includes metadata_error' do
      let(:response_payload) do
        base_payload.merge(metadata_error: 'metadata collection failed')
      end

      it 'keeps HTML success and records metadata_error as telemetry', :aggregate_failures do
        result = execute

        expect(result.body).to include('ok')
        expect(result.transport_meta).to include('metadata_error' => 'metadata collection failed')
      end
    end

    context 'when the browser ends on a private literal address' do
      let(:policy) { Html2rss::RequestService::Policy.new }

      it 'refuses loopback, private, IPv6 loopback, and local-host final urls', :aggregate_failures do
        %w[https://127.0.0.1/ https://10.0.0.5/feed https://[::1]/ https://localhost/].each do |final_url|
          allow(self).to receive(:raw_response_body).and_return(JSON.generate(base_payload.merge(final_url:)))

          expect { described_class.new(ctx).execute }
            .to raise_error(Html2rss::RequestService::PrivateNetworkDenied)
        end
      end
    end

    context 'when the final url is public' do
      let(:ctx) do
        Html2rss::RequestService::Context.new(
          url: 'https://example.com', request: request_config, policy:, budget:, relation: :advertised_feed,
          advertisement: instance_double(Html2rss::RequestService::FeedAdvertisement)
        )
      end
      let(:response_payload) { base_payload.merge(final_url: 'https://redacted.example/after/') }

      it 'validates it as a redirect hop from the requested url and keeps it', :aggregate_failures do
        expect(execute.url.to_s).to eq('https://redacted.example/after/')
        expect(policy).to have_received(:validate_redirect!).with(
          from_url: ctx.url, to_url: Html2rss::Url.from_absolute('https://redacted.example/after/'),
          origin_url: ctx.origin_url, relation: ctx.relation, advertisement: ctx.advertisement
        )
      end
    end

    context 'when the final url is not a web url' do
      it 'keeps the requested url without a hop check', :aggregate_failures do
        ['about:blank', 'chrome-error://chromewebdata/', 'ftp://files.example/x'].each do |final_url|
          allow(self).to receive(:raw_response_body).and_return(JSON.generate(base_payload.merge(final_url:)))

          expect(described_class.new(ctx).execute.url.to_s).to eq('https://example.com/')
        end
        expect(policy).not_to have_received(:validate_redirect!)
      end
    end

    context 'when the final url is in shared address space' do
      let(:policy) { Html2rss::RequestService::Policy.new }
      let(:response_payload) { base_payload.merge(final_url: 'https://100.64.0.1/') }

      it 'is refused' do
        expect { execute }.to raise_error(Html2rss::RequestService::PrivateNetworkDenied)
      end
    end

    context 'when the final url downgrades to http' do
      let(:policy) { Html2rss::RequestService::Policy.new }
      let(:response_payload) { base_payload.merge(final_url: 'http://example.com/') }

      it 'raises the downgrade error' do
        expect { execute }.to raise_error(Html2rss::RequestService::UnsupportedUrlScheme)
      end
    end

    context 'when a follow-up ends on another origin' do
      let(:ctx) do
        Html2rss::RequestService::Context.new(
          url: 'https://example.com/b', request: request_config, policy:, budget:, relation: :same_origin_follow_up,
          origin_url: Html2rss::Url.from_absolute('https://example.com/a')
        )
      end
      let(:response_payload) { base_payload.merge(final_url: 'https://other.example/') }

      it 'raises CrossOriginFollowUpDenied' do
        allow(policy).to receive(:validate_redirect!) { |**hop| Html2rss::RequestService::Policy.new.validate_redirect!(**hop) }

        expect { execute }.to raise_error(Html2rss::RequestService::CrossOriginFollowUpDenied)
      end
    end

    context 'when the final url is unparseable' do
      let(:response_payload) { base_payload.merge(final_url: 'not a url') }

      it 'keeps the requested url without a hop check', :aggregate_failures do
        expect(execute.url.to_s).to eq('https://example.com/')
        expect(policy).not_to have_received(:validate_redirect!)
      end
    end

    context 'when upstream payload is invalid JSON' do
      let(:raw_response_body) { 'not-json' }

      it 'raises BotasaurusServiceFailed' do
        expect { execute }
          .to raise_error(Html2rss::RequestService::BotasaurusServiceFailed, /JSON parse failed/)
      end
    end

    context 'when the scrape envelope omits html on success' do
      let(:response_payload) do
        {
          url: 'https://example.com/',
          final_url: 'https://redacted.example/path/',
          status_code: 200,
          diagnostics: { request_id: 'req-missing-html' }
        }
      end

      it 'raises because html is required' do
        expect { execute }
          .to raise_error(Html2rss::RequestService::BotasaurusServiceFailed, /requires html/)
      end
    end

    context 'when upstream reports challenge_block' do
      let(:response_status) { 502 }
      let(:response_payload) do
        {
          url: 'https://example.com/',
          error: 'Challenge block detected',
          error_category: 'challenge_block',
          diagnostics: {
            request_id: 'req-challenge',
            challenge: { blocked: true, detected: true, marker: 'Just a moment...' }
          }
        }
      end

      it 'raises BlockedSurfaceDetected' do
        expect { execute }
          .to raise_error(Html2rss::RequestService::BlockedSurfaceDetected, /Blocked surface detected/)
      end

      it 'attaches challenge transport_meta on BlockedSurfaceDetected', :aggregate_failures do
        expect { execute }.to raise_error(Html2rss::RequestService::BlockedSurfaceDetected) do |error|
          expect(error.transport_meta).to include(
            'request_id' => 'req-challenge',
            'error_category' => 'challenge_block'
          )
          expect(error.transport_meta['challenge']).to include(
            'blocked' => true,
            'detected' => true,
            'marker' => 'Just a moment...'
          )
        end
      end
    end

    it 'maps timeout errors to RequestTimedOut' do
      stub_request(:post, 'http://localhost:4010/scrape')
        .to_raise(HTTPX::TimeoutError.new({ request_timeout: 5 }, 'Timed out'))

      expect { execute }
        .to raise_error(Html2rss::RequestService::RequestTimedOut, /Timed out/)
    end

    it 'leaves timeout_phase nil on transport-hop timeouts', :aggregate_failures do
      stub_request(:post, 'http://localhost:4010/scrape')
        .to_raise(HTTPX::TimeoutError.new({ request_timeout: 5 }, 'Timed out'))

      expect { execute }.to raise_error(Html2rss::RequestService::RequestTimedOut) do |error|
        expect(error.timeout_phase).to be_nil
      end
    end

    it 'maps network errors to BotasaurusConnectionFailed naming only the failure class', :aggregate_failures do
      stub_request(:post, 'http://localhost:4010/scrape')
        .to_raise(HTTPX::ConnectionError.new('Connection refused for localhost port 4010'))

      expect { execute }.to raise_error(Html2rss::RequestService::BotasaurusConnectionFailed) do |error|
        expect(error.message).to eq('Botasaurus service unreachable (HTTPX::ConnectionError)')
        expect(error.message).not_to match(/localhost|4010/)
      end
    end

    it 'raises configuration error when BOTASAURUS_SCRAPER_URL is missing' do
      ClimateControl.modify(BOTASAURUS_SCRAPER_URL: nil) do
        expect { execute }
          .to raise_error(
            Html2rss::RequestService::BotasaurusNotConfigured,
            /BOTASAURUS_SCRAPER_URL is required/
          )
      end
    end

    it 'reads a blank BOTASAURUS_SCRAPER_URL as missing' do
      ClimateControl.modify(BOTASAURUS_SCRAPER_URL: ' ') do
        expect { execute }
          .to raise_error(Html2rss::RequestService::BotasaurusNotConfigured, /BOTASAURUS_SCRAPER_URL is required/)
      end
    end

    it 'raises configuration error when BOTASAURUS_SCRAPER_URL is invalid' do
      ClimateControl.modify(BOTASAURUS_SCRAPER_URL: 'not-a-url') do
        expect { execute }
          .to raise_error(Html2rss::RequestService::BotasaurusNotConfigured, /is invalid/)
      end
    end
  end
end
