# frozen_string_literal: true

require 'spec_helper'
require 'brotli'
require 'stringio'
require 'zlib'

RSpec.describe Html2rss::RequestService::HttpxStrategy do
  subject(:execute) { described_class.new(ctx).execute }

  let(:policy) do
    instance_double(
      Html2rss::RequestService::Policy,
      max_redirects: 3,
      total_timeout_seconds: 30,
      connect_timeout_seconds: 5,
      read_timeout_seconds: 10,
      attempt_timeout_seconds: 15.0,
      max_stream_bytes: 1_048_576,
      max_inflate_bytes: 1_048_576,
      max_decompressed_bytes_for: 5_242_880,
      max_decompressed_bytes: 5_242_880,
      allow_private_networks?: false,
      validate_request!: nil,
      validate_redirect!: nil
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
  let(:ctx) do
    Html2rss::RequestService::Context.new(
      url: 'https://example.com',
      policy:,
      budget:
    )
  end

  before do
    WebMock.enable!
    stub_request(:get, 'https://example.com')
      .to_return(status: 200, body: '<html>hello</html>', headers: { 'Content-Type' => 'text/html' })
  end

  it 'consumes budget, validates the request, and returns a response', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- core request flow
    result = execute

    expect(budget).to have_received(:consume!)
    expect(policy).to have_received(:validate_request!).with(
      url: ctx.url,
      origin_url: ctx.origin_url,
      relation: :initial,
      advertisement: nil
    )
    expect(result).to be_a(Html2rss::RequestService::Response)
    expect(result.body).to eq('<html>hello</html>')
    expect(result.status).to eq(200)
  end

  it 'raises when streamed bytes exceed the configured limit' do # rubocop:disable RSpec/ExampleLength -- byte streaming check
    allow(policy).to receive(:max_stream_bytes).and_return(5)
    stub_request(:get, 'https://example.com')
      .to_return(status: 200, body: '1234567890', headers: { 'Content-Type' => 'text/html' })

    expect { execute }.to raise_error(
      Html2rss::RequestService::ResponseTooLarge,
      'Response exceeded 5 bytes'
    )
  end

  it 'refuses any body whose announced length passes the transport ceiling' do
    allow(policy).to receive(:max_stream_bytes).and_return(5)
    stub_request(:get, 'https://example.com')
      .to_return(status: 200, body: '{}', headers: { 'Content-Type' => 'application/json', 'Content-Length' => '6' })

    expect { execute }.to raise_error(Html2rss::RequestService::ResponseTooLarge, 'Response exceeded 5 bytes')
  end

  it 'refuses an HTML page from its announced length, before the body is read', :aggregate_failures do
    allow(policy).to receive(:max_decompressed_bytes).and_return(5)
    stub_request(:get, 'https://example.com')
      .to_return(status: 200, body: '1234567890', headers: { 'Content-Type' => 'text/html',
                                                             'Content-Length' => '10' })

    expect { execute }.to raise_error(Html2rss::RequestService::ResponseTooLarge, 'Response exceeded 5 bytes')
  end

  it 'keeps the feed allowance for a feed that announces more than the HTML cap' do
    allow(policy).to receive(:max_decompressed_bytes).and_return(5)
    stub_request(:get, 'https://example.com')
      .to_return(status: 200, body: '<rss/>xxxx', headers: { 'Content-Type' => 'application/rss+xml',
                                                             'Content-Length' => '10' })

    expect(execute.body).to eq('<rss/>xxxx')
  end

  # rubocop:disable-next RSpec/ExampleLength -- one table of headers the early check must let through
  it 'leaves a body it cannot judge from headers to the post-read check', :aggregate_failures do
    allow(policy).to receive(:max_decompressed_bytes).and_return(9)
    [{ 'Content-Type' => 'text/html', 'Content-Length' => '9' }, { 'Content-Type' => 'text/html' },
     { 'Content-Type' => 'text/plain', 'Content-Length' => '10' }].each do |headers|
      stub_request(:get, 'https://example.com').to_return(status: 200, body: '<p>12345</p>', headers:)

      expect(execute.body).to eq('<p>12345</p>'), headers.inspect
    end
  end

  it 'raises blocked-surface classification when response body is an anti-bot interstitial' do # rubocop:disable RSpec/ExampleLength -- challenge detection check
    body = '<html><head><title>Just a moment...</title></head>' \
           '<body>Checking your browser before accessing example.com.</body></html>'
    stub_request(:get, 'https://example.com')
      .to_return(status: 200, body:, headers: { 'Content-Type' => 'text/html' })

    expect { execute }
      .to raise_error(Html2rss::RequestService::BlockedSurfaceDetected, /Blocked surface detected/)
  end

  [
    {
      label: 'gzip',
      encode: lambda { |html|
        StringIO.new.tap { |io| Zlib::GzipWriter.wrap(io) { |gzip| gzip.write(html) } }.string
      }
    }
  ].each do |codec|
    context "when #{codec[:label]} HTML is labeled application/octet-stream" do
      let(:html) { '<!DOCTYPE html><html><body><div>decoded stream</div></body></html>' }

      before do
        stub_request(:get, 'https://example.com')
          .to_return(
            status: 200,
            body: codec[:encode].call(html),
            headers: { 'Content-Type' => 'application/octet-stream' }
          )
      end

      it 'decodes the body, which the trusted octet-stream label still keeps from being HTML', :aggregate_failures do
        response = execute

        expect(response.body).to eq(html)
        expect(response).not_to be_html_response
      end
    end
  end

  # Each bomb inflates far past every ceiling, then breaks (zeroed checksum, or a truncated brotli stream): an
  # inflate-then-measure decoder hits the break, falls back to the small raw body and returns it; only a bounded
  # decoder raises first.
  {
    'unlabeled gzip' => [{}, ->(data) { Zlib.gzip(data)[0...-8] + ("\0" * 8) }],
    'labeled gzip' => [{ 'Content-Encoding' => 'gzip' }, ->(data) { Zlib.gzip(data)[0...-8] + ("\0" * 8) }],
    'labeled deflate' => [{ 'Content-Encoding' => 'deflate' }, ->(data) { Zlib.deflate(data)[0...-4] + ("\0" * 4) }],
    'labeled brotli' => [{ 'Content-Encoding' => 'br' }, ->(data) { Brotli.deflate(data, quality: 1)[0...-2] }]
  }.each do |label, (headers, bomb)|
    it "refuses a #{label} body that inflates past the decompressed ceiling" do
      stub_request(:get, 'https://example.com')
        .to_return(status: 200, body: bomb.call('a' * 16 * 1_048_576), headers: { 'Content-Type' => 'text/html',
                                                                                  **headers })

      expect { execute }.to raise_error(Html2rss::RequestService::ResponseTooLarge)
    end
  end

  it 'raises MalformedResponse instead of parsing a labeled gzip body that fails to inflate' do
    stub_request(:get, 'https://example.com')
      .to_return(status: 200, body: Zlib.gzip('<html>x</html>')[0...-8] + ("\0" * 8),
                 headers: { 'Content-Type' => 'text/html', 'Content-Encoding' => 'gzip' })

    expect { execute }.to raise_error(Html2rss::RequestService::MalformedResponse)
  end

  describe 'redirect handling' do
    it 'follows redirects and validates hops', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- redirect verification
      stub_request(:get, 'https://example.com')
        .to_return(status: 301, headers: { 'Location' => 'https://example.com/final' })
      stub_request(:get, 'https://example.com/final')
        .to_return(status: 200, body: '<html>final</html>', headers: { 'Content-Type' => 'text/html' })

      result = execute

      expect(policy).to have_received(:validate_redirect!).with(
        from_url: ctx.url,
        to_url: Html2rss::Url.from_absolute('https://example.com/final'),
        origin_url: ctx.origin_url,
        relation: :initial,
        advertisement: nil
      )
      expect(result.status).to eq(200)
      expect(result.body).to eq('<html>final</html>')
      expect(result.url.to_s).to eq('https://example.com/final')
    end

    it 'validates hops of an advertised feed with the page advertisement' do # rubocop:disable RSpec/ExampleLength -- redirect verification
      advertisement = Html2rss::RequestService::FeedAdvertisement.from_document(
        Nokogiri::HTML5('<head></head>'), page_url: 'https://example.com/'
      )
      ctx = Html2rss::RequestService::Context.new(url: 'https://example.com', policy:, budget:,
                                                  relation: :advertised_feed, advertisement:)
      stub_request(:get, 'https://example.com').to_return(status: 301,
                                                          headers: { 'Location' => 'https://example.net/f' })
      stub_request(:get, 'https://example.net/f').to_return(status: 200, body: '<rss></rss>')

      described_class.new(ctx).execute

      expect(policy).to have_received(:validate_redirect!).with(hash_including(advertisement:))
    end

    it 'raises when redirect limit is reached and cannot be retried' do # rubocop:disable RSpec/ExampleLength -- multi-hop redirect limit
      stub_request(:get, 'https://example.com')
        .to_return(status: 301, headers: { 'Location' => 'https://example.com/1' })
      stub_request(:get, 'https://example.com/1')
        .to_return(status: 301, headers: { 'Location' => 'https://example.com/2' })
      stub_request(:get, 'https://example.com/2')
        .to_return(status: 301, headers: { 'Location' => 'https://example.com/3' })
      stub_request(:get, 'https://example.com/3')
        .to_return(status: 301, headers: { 'Location' => 'https://example.com/4' })
      stub_request(:get, 'https://example.com/4')
        .to_return(status: 301, headers: { 'Location' => 'https://example.com/4' })

      expect { execute }.to raise_error(Html2rss::RequestService::RedirectLimitReached)
    end

    it 'retries the terminal redirect location once and succeeds', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- terminal redirect retry
      stub_request(:get, 'https://example.com')
        .to_return(status: 301, headers: { 'Location' => 'https://example.com/1' })
      stub_request(:get, 'https://example.com/1')
        .to_return(status: 301, headers: { 'Location' => 'https://example.com/2' })
      stub_request(:get, 'https://example.com/2')
        .to_return(status: 301, headers: { 'Location' => 'https://example.com/3' })
      stub_request(:get, 'https://example.com/3')
        .to_return(status: 301, headers: { 'Location' => 'https://example.com/terminal' })
      stub_request(:get, 'https://example.com/terminal')
        .to_return(status: 200, body: '<html>terminal-success</html>', headers: { 'Content-Type' => 'text/html' })

      result = execute
      expect(result.status).to eq(200)
      expect(result.body).to eq('<html>terminal-success</html>')
      expect(result.url.to_s).to eq('https://example.com/terminal')
      expect(budget).to have_received(:consume!).once
    end

    it 'resolves a terminal redirect Location against the current URL as a browser does', :aggregate_failures do
      allow(policy).to receive(:max_redirects).and_return(0)
      stub_request(:get, 'https://example.com').to_return(status: 301, headers: { 'Location' => '\\final\\page' })
      stub_request(:get, 'https://example.com/final/page')
        .to_return(status: 200, body: '<html>ok</html>', headers: { 'Content-Type' => 'text/html' })

      expect(execute.url.to_s).to eq('https://example.com/final/page')
    end

    context 'with caller-supplied headers' do
      let(:ctx) do
        Html2rss::RequestService::Context.new(
          url: 'https://example.com', policy:, budget:,
          headers: { 'User-Agent' => 'html2rss-spec', 'Accept' => 'text/html', 'Accept-Language' => 'en',
                     'Authorization' => 'Bearer secret', 'Cookie' => 'session=1', 'X-Api-Key' => 'k' }
        )
      end
      let(:safe_headers) { { 'User-Agent' => 'html2rss-spec', 'Accept' => 'text/html', 'Accept-Language' => 'en' } }
      let(:sent) do
        lambda do |url|
          WebMock::RequestRegistry.instance.requested_signatures.hash.keys
                                  .select { |signature| signature.uri == WebMock::Util::URI.normalize_uri(url) }
                                  .map { |signature| signature.headers.transform_keys(&:downcase) }
                                  .tap { |sent_headers| raise "no request to #{url}" if sent_headers.empty? }
        end
      end

      {
        'a hop to another host' => %w[https://other.example.net/final],
        'a hop to another port' => %w[https://example.com:8443/final],
        'a same-origin hop after leaving the origin' => %w[https://other.example.net/1 https://other.example.net/final]
      }.each do |label, hops|
        it "sends only User-Agent, Accept, Accept-Language and Accept-Encoding on #{label}", :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- redirect chain setup
          ['https://example.com', *hops].each_cons(2) do |from, to|
            stub_request(:get, from).to_return(status: 302, headers: { 'Location' => to })
          end
          stub_request(:get, hops.last).to_return(status: 200, body: '<html>x</html>',
                                                  headers: { 'Content-Type' => 'text/html' })

          execute
          hops.each do |hop|
            expect(sent.call(hop)).to all(include(*safe_headers.keys.map(&:downcase), 'accept-encoding'))
            expect(sent.call(hop).flat_map(&:keys)).not_to include('authorization', 'cookie', 'x-api-key')
          end
        end
      end

      it 'sends only the safe headers on a cross-origin advertised-feed follow-up', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- follow-up setup
        feed = ctx.follow_up(url: 'https://feeds.example.net/rss', relation: :advertised_feed)
        stub_request(:get, 'https://feeds.example.net/rss').to_return(status: 200, body: '<rss></rss>')

        described_class.new(feed).execute
        expect(sent.call('https://feeds.example.net/rss')).to all(include(*safe_headers.keys.map(&:downcase)))
        expect(sent.call('https://feeds.example.net/rss').flat_map(&:keys))
          .not_to include('authorization', 'cookie', 'x-api-key')
      end

      it 'keeps caller headers on a same-origin follow-up' do
        page = ctx.follow_up(url: 'https://example.com/page/2', relation: :pagination)
        stub_request(:get, 'https://example.com/page/2')
          .with(headers: { 'Authorization' => 'Bearer secret', 'Cookie' => 'session=1', 'X-Api-Key' => 'k' })
          .to_return(status: 200, body: '<html>x</html>', headers: { 'Content-Type' => 'text/html' })

        expect(described_class.new(page).execute.status).to eq(200)
      end

      it 'treats Authorization like Cookie on a hop to a differently spelled same origin' do # rubocop:disable RSpec/ExampleLength -- redirect setup
        stub_request(:get, 'https://example.com')
          .to_return(status: 301, headers: { 'Location' => 'HTTPS://EXAMPLE.COM:443/final' })
        stub_request(:get, 'https://example.com/final')
          .with(headers: { 'Authorization' => 'Bearer secret', 'Cookie' => 'session=1' })
          .to_return(status: 200, body: '<html>x</html>', headers: { 'Content-Type' => 'text/html' })

        expect(execute.status).to eq(200)
      end

      [{}, { 'Retry-After' => '0' }].each do |delay|
        it "keeps caller headers stripped after a chain returns to the origin #{delay}", :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- redirect chain setup
          stub_request(:get, 'https://example.com')
            .to_return(status: 302, headers: { 'Location' => 'https://other.example.net/x', **delay })
          stub_request(:get, 'https://other.example.net/x')
            .to_return(status: 302, headers: { 'Location' => 'https://example.com/final' })
          stub_request(:get, 'https://example.com/final')
            .to_return(status: 200, body: '<html>x</html>', headers: { 'Content-Type' => 'text/html' })

          execute
          expect(sent.call('https://example.com/final')).to all(include(*safe_headers.keys.map(&:downcase)))
          expect(sent.call('https://example.com/final').flat_map(&:keys))
            .not_to include('authorization', 'cookie', 'x-api-key')
        end
      end

      it 'keeps caller headers on a same-origin hop' do
        stub_request(:get, 'https://example.com').to_return(status: 302, headers: { 'Location' => '/final' })
        stub_request(:get, 'https://example.com/final')
          .with(headers: { 'Authorization' => 'Bearer secret', 'Cookie' => 'session=1', 'X-Api-Key' => 'k' })
          .to_return(status: 200, body: '<html>x</html>', headers: { 'Content-Type' => 'text/html' })

        expect(execute.status).to eq(200)
      end

      it 'drops caller credentials when retrying a cross-origin terminal redirect', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- redirect chain setup
        (%w[https://example.com] + (1..4).map { |hop| "https://other.example.net/#{hop}" }).each_cons(2) do |from, to|
          stub_request(:get, from).to_return(status: 302, headers: { 'Location' => to })
        end
        stub_request(:get, 'https://other.example.net/4')
          .to_return(status: 200, body: '<html>x</html>', headers: { 'Content-Type' => 'text/html' })

        expect(execute.status).to eq(200)
        expect(sent.call('https://other.example.net/4').flat_map(&:keys)).not_to include('authorization', 'cookie',
                                                                                         'x-api-key')
      end
    end

    it 'returns the response without raising RedirectLimitReached for 304 Not Modified' do
      stub_request(:get, 'https://example.com')
        .to_return(status: 304, headers: {})

      expect(execute.status).to eq(304)
    end

    it 'returns the response without raising RedirectLimitReached for 3xx responses without Location header' do
      stub_request(:get, 'https://example.com')
        .to_return(status: 300, body: '<html>choices</html>', headers: { 'Content-Type' => 'text/html' })

      expect(execute.status).to eq(300)
    end
  end

  context 'when upstream returns Content-Encoding br' do
    let(:html) { '<!DOCTYPE html><html><body><div>brotli decoded</div></body></html>' }

    before do
      stub_request(:get, 'https://example.com')
        .to_return(
          status: 200,
          body: Brotli.deflate(html),
          headers: { 'Content-Type' => 'text/html', 'Content-Encoding' => 'br' }
        )
    end

    it 'natively decompresses the brotli response body' do
      expect(execute.body).to eq(html)
    end
  end

  describe 'error translation' do
    it 'maps HTTPX::TimeoutError to RequestTimedOut' do
      stub_request(:get, 'https://example.com')
        .to_raise(HTTPX::TimeoutError.new({ request_timeout: 5 }, 'timed out'))

      expect { execute }.to raise_error(Html2rss::RequestService::RequestTimedOut, /timed out/)
    end

    it 'maps HTTPX::ConnectionError to ConnectionFailed' do
      stub_request(:get, 'https://example.com')
        .to_raise(HTTPX::ConnectionError.new('connection refused'))

      expect { execute }.to raise_error(Html2rss::RequestService::ConnectionFailed, /connection refused/)
    end

    # The WebMock adapter never reaches the Alt-Svc plugin, so this calls HTTPX's own parser: for
    # +Alt-Svc: h3=":443"+ it calls +URI.parse("https://:443")+, which needs stdlib's host-less parse.
    it 'parses an Alt-Svc origin without a host the way HTTPX hands it over', :aggregate_failures do
      expect { HTTPX::AltSvc.parse('h3=":443"; ma=86400').to_a }.not_to raise_error
    end

    it 'refuses to retry a terminal redirect to a non-http(s) Location', :aggregate_failures do
      allow(policy).to receive(:max_redirects).and_return(0)
      stub = stub_request(:get, 'https://example.com')
             .to_return(status: 302, headers: { 'Location' => 'file:///etc/hosts' })

      expect { execute }.to raise_error(Html2rss::RequestService::RedirectLimitReached)
      expect(stub).to have_been_requested.once
    end

    it 'maps a terminal redirect to an unparseable Location to MalformedResponse keeping the cause',
       :aggregate_failures do
      allow(policy).to receive(:max_redirects).and_return(0)
      stub_request(:get, 'https://example.com').to_return(status: 302, headers: { 'Location' => 'http://[bad' })

      expect { execute }.to raise_error(Html2rss::RequestService::MalformedResponse) { |error|
        expect(error.cause).to be_a(Html2rss::InvalidUrl)
      }
    end

    it 'sends no request when the pre-flight lookup finds nothing', :aggregate_failures do
      allow(policy).to receive(:validate_request!)
        .and_raise(Html2rss::RequestService::UnresolvableHost.new('example.com'))
      stub = stub_request(:get, 'https://example.com')

      expect { execute }.to raise_error(Html2rss::RequestService::UnresolvableHost)
      expect(stub).not_to have_been_requested
    end

    # rubocop:disable-next RSpec/ExampleLength -- redirect stub, hop stub, then both assertions
    it 'sends no follow-up request when a redirect hop does not resolve', :aggregate_failures do
      allow(policy).to receive(:validate_redirect!)
        .and_raise(Html2rss::RequestService::UnresolvableHost.new('dead.example'))
      stub_request(:get, 'https://example.com')
        .to_return(status: 302, headers: { 'Location' => 'https://dead.example/' })
      hop = stub_request(:get, 'https://dead.example/')

      expect { execute }.to raise_error(Html2rss::RequestService::UnresolvableHost)
      expect(hop).not_to have_been_requested
    end

    it 'maps HTTPX::ServerSideRequestForgeryError to PrivateNetworkDenied' do
      stub_request(:get, 'https://example.com')
        .to_raise(HTTPX::ServerSideRequestForgeryError.new('127.0.0.1 not allowed'))

      expect { execute }.to raise_error(Html2rss::RequestService::PrivateNetworkDenied, /127.0.0.1/)
    end

    # rubocop:disable-next RSpec/ExampleLength -- slot spend plus per-request retry override
    it 'maps HTTPX retry recursion SystemStackError to ConnectionFailed after one budget slot',
       :aggregate_failures do
      session = instance_double(described_class.base_session.class)
      allow(described_class).to receive_messages(base_session: session, base_ssrf_session: session)
      allow(session).to receive(:with).and_return(session)
      allow(session).to receive(:on_response_started) { session }
      allow(session).to receive(:on_response_body_chunk) { session }
      allow(session).to receive(:get).and_raise(SystemStackError, 'stack level too deep')

      expect { execute }.to raise_error(Html2rss::RequestService::ConnectionFailed, /retry recursion/)
      expect(budget).to have_received(:consume!)
      expect(session).to have_received(:with).with(
        hash_including(
          max_retries: 0,
          retry_after: described_class::RETRY_AFTER_SECONDS
        )
      )
    end
  end

  describe 'Alternative Services' do
    it 'declines them on every session, so a redirect carrying Alt-Svc cannot strand the next request' do
      connection = described_class.base_session.class.default_options.connection_class

      expect(connection.ancestors).to include(Html2rss::RequestService::AltSvcOptOut::ConnectionMethods)
    end
  end

  describe 'HTTPX retry configuration' do
    subject(:options) { described_class.base_session.class.default_options }

    it 'bounds retries on the selector timer path so ping reconnects cannot recurse', :aggregate_failures do
      expect(options.max_retries).to eq(described_class::MAX_RETRIES)
      expect(options.retry_after).to eq(described_class::RETRY_AFTER_SECONDS)
    end

    # rubocop:disable-next RSpec/ExampleLength -- deadline-bounded Ruby retries vs plugin
    it 'retries TimeoutError in Ruby without consuming extra budget slots', :aggregate_failures do
      session = instance_double(described_class.base_session.class)
      timeout = HTTPX::TimeoutError.new({ request_timeout: 5 }, 'timed out')
      raw_response = instance_double(
        HTTPX::Response,
        status: 200,
        body: StringIO.new('<html>ok</html>'),
        headers: instance_double(HTTPX::Headers, to_h: { 'content-type' => 'text/html' }),
        uri: URI('https://example.com')
      )
      outcomes = [timeout, timeout, raw_response]
      allow(described_class).to receive_messages(base_session: session, base_ssrf_session: session)
      allow(session).to receive(:with).and_return(session)
      allow(session).to receive(:on_response_started) { session }
      allow(session).to receive(:on_response_body_chunk) { session }
      allow(session).to receive(:get) do
        outcome = outcomes.shift
        raise outcome if outcome.is_a?(Exception)

        outcome
      end

      expect(execute.status).to eq(200)
      expect(budget).to have_received(:consume!).once
      expect(session).to have_received(:get).exactly(3).times
      expect(session).to have_received(:with).with(hash_including(max_retries: 0)).at_least(:once)
    end
  end

  describe 'budget slot per request' do
    it 'raises before any network I/O when the budget is exhausted', :aggregate_failures do
      allow(budget).to receive(:consume!).and_raise(Html2rss::RequestService::RequestBudgetExceeded)

      expect { execute }.to raise_error(Html2rss::RequestService::RequestBudgetExceeded)
      expect(a_request(:get, 'https://example.com')).not_to have_been_made
      expect(policy).not_to have_received(:validate_request!)
    end

    it 'spends one slot across transport retries and a terminal-redirect retry', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one scenario, one pinned count
      session = instance_double(described_class.base_session.class)
      timeout = HTTPX::TimeoutError.new({ request_timeout: 5 }, 'timed out')
      redirect = instance_double(HTTPX::Response, status: 301, uri: URI('https://example.com'),
                                                  headers: { 'location' => 'https://example.com/terminal' })
      ok = instance_double(
        HTTPX::Response, status: 200, body: StringIO.new('<html>ok</html>'), uri: URI('https://example.com/terminal'),
                         headers: instance_double(HTTPX::Headers, to_h: { 'content-type' => 'text/html' })
      )
      allow(redirect).to receive(:is_a?).and_return(false)
      allow(redirect).to receive(:is_a?).with(HTTPX::Response).and_return(true)
      outcomes = [timeout, timeout, redirect, ok]
      allow(described_class).to receive_messages(base_session: session, base_ssrf_session: session)
      allow(session).to receive(:with).and_return(session)
      allow(session).to receive(:on_response_started) { session }
      allow(session).to receive(:on_response_body_chunk) { session }
      allow(session).to receive(:get) { (o = outcomes.shift).is_a?(Exception) ? raise(o) : o }

      expect(execute.status).to eq(200)
      expect(session).to have_received(:get).exactly(4).times
      expect(budget).to have_received(:consume!).once
    end
  end

  it 'leaves inflation to CompressedBody and anchors redirect headers to the requested URL', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- session option capture
    options = {}
    session = instance_double(described_class.base_session.class)
    allow(described_class).to receive(:base_ssrf_session).and_return(session)
    allow(session).to receive(:with) { |given| options.replace(given) && session }
    allow(session).to receive_messages(on_response_started: session, on_response_body_chunk: session)
    allow(session).to receive(:get).and_raise(Html2rss::RequestService::RequestTimedOut)

    expect { execute }.to raise_error(Html2rss::RequestService::RequestTimedOut)
    expect(options).to include(decompress_response_body: false, resolver_class: :system, max_redirects: 3,
                               follow_insecure_redirects: false, redirect_headers: an_instance_of(Proc))
  end

  describe 'transient retries' do
    subject(:execute) { described_class.new(ctx, sleeper: ->(seconds) { clock[:sleeps] << seconds }).execute }

    # The fake sleeper advances the monotonic clock the per-execute deadline is measured on.
    let(:clock) { { now: 1_000.0, sleeps: [] } }
    let(:ok) { { status: 200, body: '<html>ok</html>', headers: { 'Content-Type' => 'text/html' } } }

    before do
      allow(Process).to receive(:clock_gettime).and_call_original
      allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) do
        clock[:now] + clock[:sleeps].sum
      end
    end

    [408, 429, 500, 503].each do |status|
      it "retries HTTP #{status} and returns the next success", :aggregate_failures do
        stub_request(:get, 'https://example.com').to_return({ status: }, ok)

        expect(execute.status).to eq(200)
        expect(clock[:sleeps]).to eq([1.0])
        expect(a_request(:get, 'https://example.com')).to have_been_made.twice
      end
    end

    [400, 403, 404, 410].each do |status|
      it "never retries HTTP #{status}", :aggregate_failures do
        stub_request(:get, 'https://example.com').to_return({ status: }, ok)

        expect(execute.status).to eq(status)
        expect(clock[:sleeps]).to be_empty
      end
    end

    it 'backs off 1s doubling and returns the last response after 3 retries', :aggregate_failures do
      stub_request(:get, 'https://example.com').to_return(status: 503)

      expect(execute.status).to eq(503)
      expect(clock[:sleeps]).to eq([1.0, 2.0, 4.0])
      expect(a_request(:get, 'https://example.com')).to have_been_made.times(4)
      expect(budget).to have_received(:consume!).once
    end

    [Errno::ECONNRESET, EOFError].each do |error_class|
      it "retries #{error_class} and returns the next success", :aggregate_failures do
        stub_request(:get, 'https://example.com').to_raise(error_class).then.to_return(ok)

        expect(execute.status).to eq(200)
        expect(clock[:sleeps]).to eq([1.0])
      end
    end

    it 'never retries a refused connection', :aggregate_failures do
      stub_request(:get, 'https://example.com').to_raise(Errno::ECONNREFUSED).then.to_return(ok)

      expect { execute }.to raise_error(Html2rss::RequestService::ConnectionFailed)
      expect(clock[:sleeps]).to be_empty
    end

    it 'shares the 3-retry limit between timeouts and transient statuses', :aggregate_failures do
      timeout = HTTPX::TimeoutError.new({ request_timeout: 5 }, 'timed out')
      stub_request(:get, 'https://example.com').to_raise(timeout).then.to_return(status: 503).then
                                               .to_raise(timeout).then.to_return({ status: 502 }, ok)

      expect(execute.status).to eq(502)
      expect(a_request(:get, 'https://example.com')).to have_been_made.times(4)
    end

    it 'sleeps through SLEEPER when no sleeper is injected' do
      stub_const('Html2rss::RequestService::HttpxStrategy::SLEEPER', ->(seconds) { clock[:sleeps] << seconds })
      stub_request(:get, 'https://example.com').to_return({ status: 503 }, ok)

      expect { described_class.new(ctx).execute }.to change { clock[:sleeps] }.to([1.0])
    end

    it 'starts each retry from the requested URL after a terminal-redirect retry', :aggregate_failures do
      allow(policy).to receive(:max_redirects).and_return(0)
      stub_request(:get, 'https://example.com').to_return({ status: 301, headers: { 'Location' => '/moved' } }, ok)
      stub_request(:get, 'https://example.com/moved').to_return(status: 503)

      expect(execute.status).to eq(200)
      expect(a_request(:get, 'https://example.com')).to have_been_made.twice
    end

    it 'honours a delta-seconds Retry-After above the backoff' do
      stub_request(:get, 'https://example.com').to_return({ status: 429, headers: { 'Retry-After' => '5' } }, ok)

      expect { execute }.to change { clock[:sleeps] }.to([5.0])
    end

    it 'honours an HTTP-date Retry-After' do
      retry_at = (Time.now + 8).httpdate
      stub_request(:get, 'https://example.com').to_return({ status: 503, headers: { 'Retry-After' => retry_at } }, ok)

      expect { execute }.to change { clock[:sleeps].sum }.to(be_between(6.0, 8.0))
    end

    it 'caps a long Retry-After at 60 seconds when the deadline has room' do
      allow(policy).to receive(:attempt_timeout_seconds).and_return(120.0)
      allow(budget).to receive(:effective_timeout_seconds).and_return(120.0)
      stub_request(:get, 'https://example.com').to_return({ status: 503, headers: { 'Retry-After' => '3600' } }, ok)

      expect { execute }.to change { clock[:sleeps] }.to([60.0])
    end

    it 'returns the response without sleeping when Retry-After outlasts the deadline', :aggregate_failures do
      stub_request(:get, 'https://example.com').to_return({ status: 429, headers: { 'Retry-After' => '20' } }, ok)

      expect(execute.status).to eq(429)
      expect(clock[:sleeps]).to be_empty
    end

    it 'stops retrying once backoff plus a minimal attempt no longer fits the budget', :aggregate_failures do
      allow(budget).to receive(:effective_timeout_seconds).and_return(3.5)
      stub_request(:get, 'https://example.com').to_return(status: 503)

      expect(execute.status).to eq(503)
      expect(clock[:sleeps]).to eq([1.0])
      expect(a_request(:get, 'https://example.com')).to have_been_made.twice
    end
  end

  describe 'per-request deadline ceiling' do
    # Single probe bag keeps this group at the MultipleMemoizedHelpers ceiling.
    let(:deadline_probe) do
      timeouts = {}
      session = instance_double(described_class.base_session.class)
      raw_response = instance_double(
        HTTPX::Response,
        status: 200,
        body: StringIO.new('<html>ok</html>'),
        headers: instance_double(HTTPX::Headers, to_h: { 'content-type' => 'text/html' }),
        uri: URI('https://example.com')
      )
      allow(described_class).to receive_messages(base_session: session, base_ssrf_session: session)
      allow(session).to receive(:with) do |options|
        timeouts.replace(options.fetch(:timeout))
        session
      end
      allow(session).to receive(:on_response_started) { session }
      allow(session).to receive(:on_response_body_chunk) { session }
      allow(session).to receive(:get).and_return(raw_response)
      { timeouts: }
    end

    # rubocop:disable-next RSpec/ExampleLength -- budget vs ceiling timeout wiring
    it 'caps operation_timeout and total_request_timeout at connect + read when budget is larger',
       :aggregate_failures do
      allow(policy).to receive_messages(total_timeout_seconds: 50, connect_timeout_seconds: 5,
                                        read_timeout_seconds: 10)
      allow(budget).to receive(:effective_timeout_seconds).and_return(50.0)
      timeouts = deadline_probe.fetch(:timeouts)

      execute

      expect(timeouts[:operation_timeout]).to be_within(0.05).of(15.0)
      expect(timeouts[:request_timeout]).to be_within(0.05).of(15.0)
      expect(timeouts[:total_request_timeout]).to be_within(0.05).of(15.0)
    end

    # rubocop:disable-next RSpec/ExampleLength -- remaining budget still wins when smaller
    it 'respects a smaller remaining budget deadline below the connect + read ceiling',
       :aggregate_failures do
      allow(policy).to receive_messages(total_timeout_seconds: 50, connect_timeout_seconds: 5,
                                        read_timeout_seconds: 10)
      allow(budget).to receive(:effective_timeout_seconds).and_return(4.0)
      timeouts = deadline_probe.fetch(:timeouts)

      execute

      expect(timeouts[:operation_timeout]).to be_within(0.05).of(4.0)
      expect(timeouts[:request_timeout]).to be_within(0.05).of(4.0)
      expect(timeouts[:total_request_timeout]).to be_within(0.05).of(4.0)
    end
  end
end
