# frozen_string_literal: true

require 'socket'
require 'spec_helper'

RSpec.describe Html2rss::RequestService::AltSvcOptOut do
  describe 'the HTTPX hook' do
    it 'overrides a private Connection method HTTPX still defines' do
      expect(HTTPX::Connection.private_instance_methods).to include(:build_altsvc_connection)
    end
  end

  # blog.mozilla.org answers the root with a redirect and +Alt-Svc: h3=":443"+. HTTPX turns that into a
  # second connection to the same origin that never resolves (system resolver), so the redirect target
  # was never fetched. A real socket is needed: the WebMock adapter never reaches HTTPX's Alt-Svc code.
  describe 'a redirect response that advertises an Alternative Service', :aggregate_failures do
    subject(:response) { Html2rss::RequestService::HttpxStrategy.new(ctx).execute }

    let(:server) { TCPServer.new('127.0.0.1', 0) }
    let(:policy) do
      instance_double(
        Html2rss::RequestService::Policy,
        max_redirects: 3, connect_timeout_seconds: 1, read_timeout_seconds: 2, attempt_timeout_seconds: 2.0,
        max_stream_bytes: 1_048_576, max_inflate_bytes: 1_048_576, max_decompressed_bytes: 5_242_880,
        max_decompressed_bytes_for: 5_242_880,
        allow_private_networks?: true, validate_request!: nil, validate_redirect!: nil
      )
    end
    let(:budget) do
      instance_double(Html2rss::RequestService::Budget, consume!: nil, effective_timeout_seconds: 2.0,
                                                        remaining_timeout_seconds: 2.0, elapsed_seconds: 0.0)
    end
    let(:ctx) { Html2rss::RequestService::Context.new(url: "http://127.0.0.1:#{port}/", policy:, budget:) }
    let(:acceptor) do
      listener = server # resolved here: a let cannot be first read from another thread
      # rubocop:disable-next ThreadSafety/NewThread -- a one-shot loopback server, closed in +after+
      Thread.new do
        loop { Thread.new(listener.accept) { |socket| answer(socket, listener.addr[1]) } }
      rescue IOError
        nil
      end
    end

    # Real HTTPX stack with the HTTP mocks stepped aside. The strategy memoizes its sessions, and a session
    # built while WebMock was on keeps the mock adapter, so the memos are dropped before and after.
    around do |example|
      WebMock.disable!
      reset_sessions
      VCR.turned_off { example.run }
    ensure
      reset_sessions
      WebMock.enable!
    end

    before do
      acceptor
    end

    after do
      server.close
      acceptor.join
    end

    def port = server.addr[1]

    def reset_sessions
      %i[@base_session @base_ssrf_session @base_metadata_session].each do |memo|
        Html2rss::RequestService::HttpxStrategy.instance_variable_set(memo, nil)
      end
    end

    def answer(socket, port)
      request_line = socket.gets
      return unless request_line

      path = request_line.split[1]
      nil while (line = socket.gets) && line != "\r\n"
      socket.write(path == '/' ? redirect(port) : ok)
    ensure
      socket.close
    end

    def ok = "HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\nfeed"

    def redirect(port)
      "HTTP/1.1 301 Moved Permanently\r\nLocation: http://127.0.0.1:#{port}/en/\r\n" \
        "Alt-Svc: h3=\":#{port}\"; ma=86400\r\n" \
        "Content-Length: 0\r\nConnection: close\r\n\r\n"
    end

    it 'follows the redirect instead of waiting on an alternative connection' do
      expect(response.status).to eq(200)
      expect(response.body).to eq('feed')
    end
  end
end
