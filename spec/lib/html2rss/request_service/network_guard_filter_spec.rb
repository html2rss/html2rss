# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::RequestService::NetworkGuardFilter do
  let(:guard) { Html2rss::RequestService::NetworkGuard.new(allow_private_networks: false) }
  let(:url) { Html2rss::Url.from_absolute('https://nat64.test/feed') }

  describe '.extra_options' do
    let(:inactive_event) { /"event_name":"network_guard\.nat64_inactive","httpx_version":"2\.0\.0"/ }

    it 'releases only the NAT64 prefix from the ssrf filter' do
      expect(described_class.extra_options({})).to eq(safe_private_ranges: [Html2rss::RequestService::NetworkGuard::NAT64_PREFIX])
    end

    context 'when the NAT64 release is unsupported' do
      before do
        described_class.instance_variable_set(:@warned_inactive, nil)
        allow(Html2rss::Log).to receive(:warn)
      end

      after { described_class.instance_variable_set(:@warned_inactive, nil) }

      it 'releases nothing and warns once without addresses for an untested HTTPX version', :aggregate_failures do
        stub_const('HTTPX::VERSION', '2.0.0')

        2.times { expect(described_class.extra_options({})).to eq({}) }
        expect(Html2rss::Log).to have_received(:warn).once.with(inactive_event)
      end

      it 'releases nothing when ssrf_filter no longer defines addresses=', :aggregate_failures do
        allow(HTTPX::Plugins::SsrfFilter::ConnectionMethods)
          .to receive(:method_defined?).with(:addresses=).and_return(false)

        expect(described_class.extra_options({})).to eq({})
        expect(Html2rss::Log).to have_received(:warn).once
      end
    end
  end

  describe '.denied?' do
    {
      '2001:4860:4860::8888' => false, '8.8.8.8' => false, '64:ff9b::8.8.8.8' => false,
      '10.0.0.1' => true, '::ffff:10.0.0.1' => true, '64:ff9b::10.0.0.1' => true,
      '64:ff9b::100.64.0.1' => true, '2002:0a00:0001::' => true,
      '168.63.129.16' => true, '::ffff:168.63.129.16' => true, '64:ff9b::168.63.129.16' => true,
      'fd00:ec2::254' => true
    }.each do |ip, expected|
      it "returns #{expected} for #{ip}" do
        expect(described_class.denied?(IPAddr.new(ip))).to be(expected)
      end
    end
  end

  describe 'ConnectionMethods#addresses=' do
    let(:entry) { Struct.new(:address) }
    let(:connection_class) do
      Class.new do
        attr_reader :got

        def addresses=(addrs)
          @got = addrs
        end
      end
    end
    let(:connection) do
      connection_class.prepend(described_class::ConnectionMethods)
      connection_class.new
    end

    it 'drops denied entries and forwards the rest' do
      connection.addresses = %w[64:ff9b::10.0.0.1 64:ff9b::8.8.8.8].map { |ip| entry.new(IPAddr.new(ip)) }

      expect(connection.got.map { |e| e.address.to_s }).to eq(['64:ff9b::808:808'])
    end

    it 'with the opt-in filter drops only cloud metadata entries (DNS rebinding) and keeps private ones' do
      connection_class.prepend(Html2rss::RequestService::MetadataGuardFilter::ConnectionMethods)
      ips = %w[169.254.169.254 ::ffff:100.100.100.200 192.168.0.5]
      connection_class.new.tap { |c| c.addresses = ips.map { |ip| entry.new(IPAddr.new(ip)) } }
                      .then { |c| expect(c.got.map { |e| e.address.to_s }).to eq(['192.168.0.5']) }
    end
  end

  describe 'through a real HTTPX session' do
    before { allow(HTTPX::TCP).to receive(:new).and_call_original }

    # Real HTTPX stack (filter, connection, socket layer) with the HTTP mocks stepped aside.
    # Resolution is stubbed through HTTPX's +addresses+ option (or +Addrinfo+): no DNS, no network. Sessions
    # are built inside {#with_mocks_off}, never taken from the memoized {HttpxStrategy} sessions: a mock-free
    # memoized session would leak into other examples, and one built with the mocks on keeps WebMock's adapter.
    def fetch(ip)
      with_mocks_off do
        HTTPX.plugin(described_class)
             .with(addresses: { 'nat64.test' => [ip] }, timeout: { connect_timeout: 0.2 })
             .get('https://nat64.test/feed')
      end
    end

    def with_mocks_off(&)
      WebMock.disable!
      VCR.turned_off(&)
    ensure
      WebMock.enable!
    end

    it 'sits ahead of ssrf_filter in connection method resolution (HTTPX 1.9.x ordering)' do
      session = Html2rss::RequestService::HttpxStrategy.base_ssrf_session
      ancestors = session.class.default_options.connection_class.ancestors

      expect(ancestors.index(described_class::ConnectionMethods))
        .to be < ancestors.index(HTTPX::Plugins::SsrfFilter::ConnectionMethods)
    end

    %w[64:ff9b::10.0.0.1 64:ff9b::169.254.169.254 64:ff9b::100.64.0.1 64:ff9b:1::808:808
       2002:0a00:0001:: 2001::1].each do |ip|
      it "refuses #{ip} before any socket is opened", :aggregate_failures do
        expect(fetch(ip).error).to be_a(HTTPX::ServerSideRequestForgeryError)
        expect(HTTPX::TCP).not_to have_received(:new)
      end
    end

    %w[64:ff9b::10.0.0.1 64:ff9b::169.254.169.254 64:ff9b:1::808:808 2002:0a00:0001:: 2001::1].each do |ip|
      it "has the guard deny #{ip}" do
        expect(guard.blocked_ip?(IPAddr.new(ip))).to be(true)
      end
    end

    # The session resolves the host itself, so an answer that differs from the pre-request check
    # (DNS rebinding) is what reaches this filter.
    Html2rss::RequestService::MetadataEndpoints::IP_RANGES.map(&:to_s).each do |ip|
      it "has the default session refuse the metadata address #{ip} at connect", :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- session setup
        allow(HTTPX::TCP).to receive(:new).and_raise(HTTPX::ConnectionError, 'no socket in specs')
        response = with_mocks_off do
          HTTPX.plugin(described_class).with(addresses: { 'nat64.test' => [ip] }).get('https://nat64.test/feed')
        end

        expect(response.error).to be_a(HTTPX::ServerSideRequestForgeryError)
        expect(HTTPX::TCP).not_to have_received(:new)
      end
    end

    it 'has the default session refuse a metadata address answered by the system resolver', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- resolver and socket stubs
      # Answer with lookup latency, as real DNS does: an instant answer lets HTTPX's resolver thread finish
      # before the request is attached to its connection, and on a single-family (IPv4-only) host the
      # refusal is then lost as an untyped HTTPX::Error.
      allow(Addrinfo).to receive(:getaddrinfo) do
        sleep 0.05
        [Addrinfo.tcp('168.63.129.16', 443)]
      end
      allow(HTTPX::TCP).to receive(:new).and_raise(HTTPX::ConnectionError, 'no socket in specs')
      response = with_mocks_off do
        HTTPX.plugin(described_class).with(resolver_class: :system).get('https://nat64.test/feed')
      end

      expect(response.error).to be_a(HTTPX::ServerSideRequestForgeryError)
      expect(Addrinfo).to have_received(:getaddrinfo).with('nat64.test', any_args)
      expect(HTTPX::TCP).not_to have_received(:new)
    end

    it 'has the opt-in session fail a request whose only answers are metadata addresses', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- session setup
      allow(HTTPX::TCP).to receive(:new).and_raise(HTTPX::ConnectionError, 'no socket in specs')
      response = with_mocks_off do
        HTTPX.plugin(Html2rss::RequestService::MetadataGuardFilter)
             .with(addresses: { 'nat64.test' => %w[169.254.169.254 168.63.129.16] })
             .get('https://nat64.test/feed')
      end

      expect(response.error).to be_a(HTTPX::ServerSideRequestForgeryError)
        .and(have_attributes(message: 'nat64.test has no allowed IP addresses'))
      expect(HTTPX::TCP).not_to have_received(:new)
    end

    it 'lets a public NAT64 address reach the socket layer', :aggregate_failures do
      expect(fetch('64:ff9b::8.8.8.8').error).not_to be_a(HTTPX::ServerSideRequestForgeryError)
      expect(HTTPX::TCP).to have_received(:new)
    end

    [
      ['an untested HTTPX version', -> { stub_const('HTTPX::VERSION', '2.0.0') }],
      ['a missing addresses= hook', lambda {
        allow(HTTPX::Plugins::SsrfFilter::ConnectionMethods).to receive(:method_defined?).and_call_original
        allow(HTTPX::Plugins::SsrfFilter::ConnectionMethods).to receive(:method_defined?)
          .with(:addresses=).and_return(false)
      }]
    ].each do |label, setup|
      it "still refuses a public NAT64 address with #{label}", :aggregate_failures do
        allow(Html2rss::Log).to receive(:warn)
        instance_exec(&setup)

        expect(fetch('64:ff9b::8.8.8.8').error).to be_a(HTTPX::ServerSideRequestForgeryError)
        expect(HTTPX::TCP).not_to have_received(:new)
      end
    end

    it 'accepts a public NAT64 address' do
      expect(guard.blocked_ip?(IPAddr.new('64:ff9b::8.8.8.8'))).to be(false)
    end
  end
end
