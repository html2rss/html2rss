# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::RequestService::Policy do
  subject(:policy) { described_class.new(resolver:, **options) }

  let(:options) { {} }
  let(:resolver) { instance_double(Resolv) }
  let(:origin_url) { Html2rss::Url.from_absolute('https://example.com/feed') }

  describe '#initialize' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    let(:options) { { max_requests: described_class::MAX_REQUESTS_CEILING + 5 } }

    it 'clamps request budgets to the policy ceiling' do
      expect(policy.max_requests).to eq(described_class::MAX_REQUESTS_CEILING)
    end
  end

  describe '#enforce_public_network!' do
    let(:url) { Html2rss::Url.from_absolute('https://example.com/x') }

    it 'delegates to the network guard without origin checks', :aggregate_failures do
      allow(resolver).to receive(:each_address).with('example.com').and_yield('8.8.8.8')

      expect { policy.enforce_public_network!(url) }.not_to raise_error
      expect { policy.enforce_public_network!(Html2rss::Url.from_absolute('http://localhost/')) }
        .to raise_error(Html2rss::RequestService::PrivateNetworkDenied)
    end

    it 'denies a public-to-private redirect by default and names the opt-in' do
      expect { redirect_hop(resolver, 'https://192.168.0.5/feed', allow: false) }
        .to raise_error(Html2rss::RequestService::PrivateNetworkDenied, /HTML2RSS_ALLOW_PRIVATE_NETWORKS=1/)
    end

    it 'follows a public-to-private redirect when the operator allows it' do
      expect { redirect_hop(resolver, 'https://192.168.0.5/feed', allow: true) }.not_to raise_error
    end

    %w[https://169.254.169.254/latest https://metadata.google.internal/x https://100.100.100.200/
       https://168.63.129.16/ https://[fd00:ec2::254]/ https://[::ffff:169.254.169.254]/].each do |target|
      it "denies a redirect to #{target} even when private networks are allowed" do
        expect { redirect_hop(resolver, target, allow: true) }
          .to raise_error(Html2rss::RequestService::PrivateNetworkDenied, /\ACloud metadata target/)
      end
    end
  end

  describe '#validate_request!' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    subject(:validate_request!) { policy.validate_request!(url:, origin_url:, relation:) }

    let(:relation) { :initial }

    context 'when the host resolves to a private IP' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com/feed') }

      before do
        allow(resolver).to receive(:each_address).with('example.com').and_yield('127.0.0.1')
      end

      it 'raises a private-network error' do
        expect { validate_request! }.to raise_error(Html2rss::RequestService::PrivateNetworkDenied, /example.com/)
      end
    end

    context 'when a follow-up leaves the origin host' do
      let(:relation) { :pagination }
      let(:url) { Html2rss::Url.from_absolute('https://other.example.com/page/2') }

      before do
        allow(resolver).to receive(:each_address)
      end

      it 'rejects the follow-up' do
        expect { validate_request! }.to raise_error(
          Html2rss::RequestService::CrossOriginFollowUpDenied,
          /other\.example\.com/
        )
      end
    end

    context 'when a follow-up downgrades from https to http on the same host' do
      let(:relation) { :auto_source }
      let(:url) { Html2rss::Url.from_absolute('http://example.com/wp-json/wp/v2/posts') }

      before do
        allow(resolver).to receive(:each_address).with('example.com').and_yield('8.8.8.8')
      end

      it 'rejects the downgrade' do
        expect { validate_request! }.to raise_error(
          Html2rss::RequestService::UnsupportedUrlScheme,
          /Follow-up downgraded from https to http/
        )
      end
    end

    context 'when the host is blocked before DNS resolution' do
      let(:url) { Html2rss::Url.from_absolute('https://localhost/feed') }

      it 'rejects localhost' do
        expect { validate_request! }.to raise_error(Html2rss::RequestService::PrivateNetworkDenied, /localhost/)
      end
    end

    context 'when the host is a known metadata hostname' do
      let(:url) do
        Html2rss::Url.from_relative(
          'https://metadata.google.internal/computeMetadata/v1/',
          'https://metadata.google.internal/computeMetadata/v1/'
        )
      end

      it 'rejects the request' do
        expect { validate_request! }.to raise_error(Html2rss::RequestService::PrivateNetworkDenied,
                                                    /metadata\.google\.internal/)
      end
    end

    context 'when the host resolves to a public IP' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com/feed') }

      before do
        allow(resolver).to receive(:each_address).with('example.com').and_yield('8.8.8.8')
      end

      it 'allows the request' do
        expect { validate_request! }.not_to raise_error
      end
    end

    context 'when DNS yields an address string that IPAddr cannot classify cleanly' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com/feed') }

      before do
        allow(resolver).to receive(:each_address).with('example.com')
                                                 .and_yield('weird-address')
                                                 .and_yield('8.8.8.8')
        allow(IPAddr).to receive(:new).and_call_original
        allow(IPAddr).to receive(:new).with('weird-address').and_raise(
          IPAddr::AddressFamilyError, 'address family must be specified'
        )
      end

      it 'ignores the malformed address and allows the request' do
        expect { validate_request! }.not_to raise_error
      end
    end

    context 'when DNS resolution returns no addresses' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com/feed') }

      before do
        allow(resolver).to receive(:each_address).with('example.com')
      end

      it 'rejects the request as unresolvable, not private' do
        expect { validate_request! }.to raise_error(Html2rss::RequestService::UnresolvableHost, /example.com/)
      end

      it 'rejects a redirect hop to it before it is followed' do
        expect do
          policy.validate_redirect!(from_url: origin_url, to_url: url, origin_url:, relation: :initial)
        end.to raise_error(Html2rss::RequestService::UnresolvableHost, /example.com/)
      end

      it 'rejects a same-origin follow-up (pagination) to it' do
        expect do
          policy.validate_request!(url:, origin_url:, relation: :pagination)
        end.to raise_error(Html2rss::RequestService::UnresolvableHost, /example.com/)
      end

      it 'rejects a captured browser response from it' do
        expect { policy.enforce_public_network!(url) }
          .to raise_error(Html2rss::RequestService::UnresolvableHost, /example.com/)
      end
    end

    context 'when DNS resolution encounters a socket error' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com/feed') }

      before do
        allow(resolver).to receive(:each_address).with('example.com')
                                                 .and_raise(SocketError, 'getaddrinfo: nodename nor servname provided')
      end

      it 'rejects the request' do
        expect { validate_request! }.to raise_error(Html2rss::RequestService::UnresolvableHost, /example.com/)
      end
    end

    context 'when the host resolves to an IPv6 loopback address' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com/feed') }

      before do
        allow(resolver).to receive(:each_address).with('example.com').and_yield('::1')
      end

      it 'rejects the request' do
        expect { validate_request! }.to raise_error(Html2rss::RequestService::PrivateNetworkDenied, /example.com/)
      end
    end

    context 'when the host resolves to an IPv6 unique local address' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com/feed') }

      before do
        allow(resolver).to receive(:each_address).with('example.com').and_yield('fd12:3456:789a::1')
      end

      it 'rejects the request' do
        expect { validate_request! }.to raise_error(Html2rss::RequestService::PrivateNetworkDenied, /example.com/)
      end
    end

    context 'when private networks are allowed' do
      let(:options) { { allow_private_networks: true } }
      let(:url) { Html2rss::Url.from_absolute('https://example.com/feed') }

      before do
        allow(resolver).to receive(:each_address).with('example.com').and_yield('127.0.0.1')
      end

      it 'allows the request' do
        expect { validate_request! }.not_to raise_error
      end
    end

    context 'when cross-origin follow-ups are allowed' do
      let(:options) { { allow_cross_origin_followups: true } }
      let(:relation) { :pagination }
      let(:url) do
        Html2rss::Url.from_absolute('https://other.example.com/page/2')
      end

      before do
        allow(resolver).to receive(:each_address).with('other.example.com').and_yield('8.8.8.8')
      end

      it 'allows the follow-up' do
        expect { validate_request! }.not_to raise_error
      end
    end
  end

  describe '#validate_request!' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    subject(:validate_follow_up!) { policy.validate_request!(url:, origin_url:, relation: :pagination) }

    let(:origin_url) { Html2rss::Url.from_absolute('https://example.com/feed') }

    before do
      allow(resolver).to receive(:each_address).and_yield('8.8.8.8')
    end

    context 'when the follow-up shares host and default port with the origin' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com:443/feed?page=2') }

      it 'allows the follow-up' do
        expect { validate_follow_up! }.not_to raise_error
      end
    end

    context 'when the follow-up shares host but uses a different port' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com:8443/feed?page=2') }

      it 'rejects the follow-up as cross-origin' do
        expect { validate_follow_up! }.to raise_error(Html2rss::RequestService::CrossOriginFollowUpDenied)
      end
    end

    context 'when the follow-up points at another host on the same port' do
      let(:url) { Html2rss::Url.from_absolute('https://example.net/feed?page=2') }

      it 'rejects the follow-up as cross-origin' do
        expect { validate_follow_up! }.to raise_error(Html2rss::RequestService::CrossOriginFollowUpDenied)
      end
    end

    context 'when both origin and follow-up are plain http' do
      let(:origin_url) { Html2rss::Url.from_absolute('http://example.com/feed') }
      let(:url) { Html2rss::Url.from_absolute('http://example.com/feed?page=2') }

      it 'allows the follow-up without a scheme error' do
        expect { validate_follow_up! }.not_to raise_error
      end
    end

    context 'when an https origin follows up over plain http' do
      let(:url) { Html2rss::Url.from_absolute('http://example.com/feed?page=2') }

      it 'names the downgraded follow-up url and its https form to retry with', :aggregate_failures do
        expect { validate_follow_up! }.to raise_error(
          Html2rss::RequestService::UnsupportedUrlScheme,
          'Follow-up downgraded from https to http for http://example.com/feed?page=2'
        ) { |error| expect(error.retry_url).to eq('https://example.com/feed?page=2') }
      end
    end
  end

  describe '#initialize' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    let(:response_with) do
      lambda do |content_type|
        Html2rss::RequestService::Response.new(
          body: '<x/>', url: Html2rss::Url.from_absolute('https://example.com/'),
          headers: { 'content-type' => content_type }, status: 200
        )
      end
    end
    let(:minimal_limits) do
      {
        connect_timeout_seconds: 1, read_timeout_seconds: 1, total_timeout_seconds: 1, max_redirects: 0,
        max_response_bytes: 1, max_decompressed_bytes: 1, max_requests: 1
      }
    end

    it 'exposes the configured limits as readers', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      limits = described_class.new(
        resolver:, connect_timeout_seconds: 2, read_timeout_seconds: 3, total_timeout_seconds: 4,
        max_redirects: 0, max_response_bytes: 100, max_decompressed_bytes: 200, max_requests: 2
      )

      expect(limits).to have_attributes(
        connect_timeout_seconds: 2, read_timeout_seconds: 3, total_timeout_seconds: 4,
        max_redirects: 0, max_response_bytes: 100, max_decompressed_bytes: 200, max_requests: 2
      )
    end

    it 'uses the documented defaults when no limits are given', :aggregate_failures do
      expect(policy).to have_attributes(
        max_redirects: 10, max_response_bytes: 10_485_760, max_decompressed_bytes: 10_485_760, max_requests: 1
      )
      expect(policy.allow_private_networks?).to be(false)
      expect(policy.allow_cross_origin_followups?).to be(false)
    end

    it 'allows feeds the feed ceiling while HTML keeps the default', :aggregate_failures do
      expect(policy.max_decompressed_bytes_for(response_with.call('application/rss+xml')))
        .to eq(described_class::MAX_FEED_RESPONSE_BYTES)
      expect(policy.max_decompressed_bytes_for(response_with.call('text/html')))
        .to eq(described_class::MAX_RESPONSE_BYTES)
      expect(policy.max_stream_bytes).to eq(described_class::MAX_FEED_RESPONSE_BYTES)
    end

    it 'keeps an explicitly configured limit for feeds', :aggregate_failures do
      limits = described_class.new(resolver:, max_response_bytes: 100, max_decompressed_bytes: 200)

      expect(limits.max_decompressed_bytes_for(response_with.call('application/rss+xml'))).to eq(200)
      expect(limits.max_stream_bytes).to eq(100)
    end

    it 'treats truthy flag values as enabled', :aggregate_failures do
      flagged = described_class.new(resolver:, allow_private_networks: 'yes', allow_cross_origin_followups: 1)

      expect(flagged.allow_private_networks?).to be(true)
      expect(flagged.allow_cross_origin_followups?).to be(true)
    end

    it 'builds the shared default policy with one request' do
      expect(described_class.default).to have_attributes(max_requests: 1, allow_private_networks?: false)
    end

    it 'accepts the lowest valid limits and rejects values below them', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      expect(described_class.new(resolver:, **minimal_limits)).to have_attributes(minimal_limits)
      expect { described_class.new(resolver:, connect_timeout_seconds: 0) }
        .to raise_error(Html2rss::Error, /connect_timeout_seconds/)
      expect { described_class.new(resolver:, read_timeout_seconds: 0) }
        .to raise_error(Html2rss::Error, /read_timeout_seconds/)
      expect { described_class.new(resolver:, total_timeout_seconds: 0) }
        .to raise_error(Html2rss::Error, /total_timeout_seconds/)
      expect { described_class.new(resolver:, max_redirects: -1) }.to raise_error(Html2rss::Error, /max_redirects/)
      expect { described_class.new(resolver:, max_response_bytes: 0) }
        .to raise_error(Html2rss::Error, /max_response_bytes/)
      expect { described_class.new(resolver:, max_decompressed_bytes: 0) }
        .to raise_error(Html2rss::Error, /max_decompressed_bytes/)
      expect { described_class.new(resolver:, max_requests: 0) }.to raise_error(Html2rss::Error, /max_requests/)
    end
  end

  describe '#initialize' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    {
      connect_timeout_seconds: 0, read_timeout_seconds: 0, total_timeout_seconds: 0, max_redirects: -1,
      max_response_bytes: 0, max_decompressed_bytes: 0, max_requests: 0
    }.each do |name, invalid|
      it "names #{name} in its error" do
        expect { described_class.new(resolver:, name => invalid) }
          .to raise_error(Html2rss::Error, /\A#{name} must be an Integer/)
      end
    end

    it 'defaults timeouts to the DEFAULTS table', :aggregate_failures do
      expect(policy.connect_timeout_seconds).to eq(described_class::DEFAULTS[:connect_timeout_seconds])
      expect(policy.read_timeout_seconds).to eq(described_class::DEFAULTS[:read_timeout_seconds])
      expect(policy.total_timeout_seconds).to eq(described_class::DEFAULTS[:total_timeout_seconds])
    end

    it 'hands the resolver and private-network flag to the network guard', :aggregate_failures do
      allow(Html2rss::RequestService::NetworkGuard).to receive(:new).and_call_original
      described_class.new(resolver:, allow_private_networks: 'yes')

      expect(Html2rss::RequestService::NetworkGuard)
        .to have_received(:new).with(allow_private_networks: true, resolver:)
    end

    it 'defaults the network guard resolver to Socket', :aggregate_failures do
      allow(Html2rss::RequestService::NetworkGuard).to receive(:new).and_call_original
      described_class.new(allow_private_networks: false)

      expect(Html2rss::RequestService::NetworkGuard)
        .to have_received(:new).with(allow_private_networks: false, resolver: Socket)
    end

    it 'is frozen' do
      expect(policy).to be_frozen
    end
  end

  describe '#validate_request!' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    before do
      allow(resolver).to receive(:each_address).and_yield('8.8.8.8')
    end

    {
      ['http://example.com/', 'http://example.com:80/'] => true,
      ['http://example.com/', 'http://example.com:8080/'] => false,
      ['http://example.com:8080/', 'http://example.com/'] => false,
      ['https://example.com/', 'https://example.com:443/'] => true,
      ['https://example.com:8443/', 'https://example.com/'] => false,
      ['http://example.com/', 'https://example.com/'] => false,
      ['https://example.com:80/', 'https://example.com/'] => false,
      ['http://example.com:443/', 'http://example.com/'] => false,
      ['http://example.com/', 'http://EXAMPLE.com/x'] => true,
      ['http://example.com/', 'http://user:pass@example.com/x'] => true,
      ['http://example.com/', 'http://example.com.evil.test/'] => false,
      ['http://example.com/', 'http://evil.test@example.net/'] => false,
      ['http://example.com/', 'http://sub.example.com/'] => false
    }.each do |(origin, target), allowed|
      it "#{allowed ? 'allows' : 'denies'} follow-up #{target} from origin #{origin}", :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        origin_url = Html2rss::Url.from_absolute(origin)
        url = Html2rss::Url.from_absolute(target)
        check = -> { policy.validate_request!(url:, origin_url:, relation: :pagination) }

        if allowed
          expect(&check).not_to raise_error
        else
          expect(&check).to raise_error(Html2rss::Error)
        end
      end
    end

    it 'raises the cross-origin error naming the url for other hosts' do
      origin_url = Html2rss::Url.from_absolute('http://example.com/')
      url = Html2rss::Url.from_absolute('http://example.net:81/x')

      expect { policy.validate_request!(url:, origin_url:, relation: :auto_source) }
        .to raise_error(Html2rss::RequestService::CrossOriginFollowUpDenied,
                        'Cross-origin follow-up denied for http://example.net:81/x')
    end

    it 'does not apply origin rules to the initial request' do
      origin_url = Html2rss::Url.from_absolute('https://example.com/')
      url = Html2rss::Url.from_absolute('http://example.net/')

      expect { policy.validate_request!(url:, origin_url:, relation: :initial) }.not_to raise_error
    end

    it 'still enforces the public-network rule when cross-origin follow-ups are allowed' do
      open_policy = described_class.new(resolver:, allow_cross_origin_followups: true)
      origin_url = Html2rss::Url.from_absolute('https://example.com/')
      url = Html2rss::Url.from_absolute('https://10.0.0.1/')

      expect { open_policy.validate_request!(url:, origin_url:, relation: :pagination) }
        .to raise_error(Html2rss::RequestService::PrivateNetworkDenied)
    end

    it 'denies an IPv4-mapped IPv6 loopback literal' do
      origin_url = Html2rss::Url.from_absolute('http://[::ffff:127.0.0.1]/')

      expect { policy.validate_request!(url: origin_url, origin_url:, relation: :initial) }
        .to raise_error(Html2rss::RequestService::PrivateNetworkDenied)
    end
  end

  describe '#validate_redirect!' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    subject(:validate_redirect!) { policy.validate_redirect!(from_url:, to_url:, origin_url:, relation:) }

    let(:from_url) { Html2rss::Url.from_absolute('https://example.com/feed') }
    let(:relation) { :initial }

    before do
      allow(resolver).to receive(:each_address).with('example.com').and_yield('8.8.8.8')
    end

    context 'when the redirect downgrades the scheme' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:to_url) { Html2rss::Url.from_absolute('http://example.com/feed') }

      it 'rejects the redirect and names the hop', :aggregate_failures do
        expect { validate_redirect! }.to raise_error(
          Html2rss::RequestService::UnsupportedUrlScheme,
          'Redirect downgraded from https://example.com/feed to http://example.com/feed'
        )
      end
    end

    context 'when the redirect stays acceptable' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:to_url) { Html2rss::Url.from_absolute('https://example.com/other') }

      it 'allows the redirect' do
        expect { validate_redirect! }.not_to raise_error
      end
    end

    context 'when a plain http redirect stays on http' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:from_url) { Html2rss::Url.from_absolute('http://example.com/feed') }
      let(:to_url) { Html2rss::Url.from_absolute('http://example.com/other') }

      it 'allows the redirect because no https downgrade happens' do
        expect { validate_redirect! }.not_to raise_error
      end
    end

    context 'when the redirect crosses origin on a follow-up request' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:relation) { :pagination }
      let(:to_url) do
        Html2rss::Url.from_absolute('https://other.example.com/other')
      end

      it 'rejects the redirect' do
        expect { validate_redirect! }.to raise_error(Html2rss::RequestService::CrossOriginFollowUpDenied,
                                                     /other\.example\.com/)
      end
    end
  end

  shared_context 'with a page advertising feeds' do # rubocop:disable RSpec/MultipleMemoizedHelpers
    let(:origin_url) { Html2rss::Url.from_absolute('https://example.com/news/') }
    let(:relation) { :advertised_feed }
    let(:page_url) { origin_url }
    let(:head) do
      <<~HTML
        <head>
          <link rel="alternate" type="application/rss+xml" href="https://feeds.example.net/show.xml">
          <link rel="alternate" type="application/rss+xml" href="http://feeds.example.net/plain.xml">
          <link rel="alternate" type="application/rss+xml" href="https://127.0.0.1/feed.xml">
          <link rel="alternate" type="application/rss+xml" href="https://metadata.google.internal/feed.xml">
        </head>
      HTML
    end
    let(:advertisement) do
      Html2rss::RequestService::FeedAdvertisement.from_document(Nokogiri::HTML5(head), page_url:)
    end
    let(:resolved_ip) { '8.8.8.8' }

    before do
      allow(resolver).to receive(:each_address) { |_host, &block| block.call(resolved_ip) }
    end
  end

  describe '#validate_request!' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    subject(:validate_request!) { policy.validate_request!(url:, origin_url:, relation:, advertisement:) }

    include_context 'with a page advertising feeds'

    let(:url) { Html2rss::Url.from_absolute('https://feeds.example.net/show.xml') }

    it 'allows a feed the page advertises on another host' do
      expect { validate_request! }.not_to raise_error
    end

    it 'fetches an advertised http feed as its https upgrade only', :aggregate_failures do
      upgraded = Html2rss::Url.from_absolute('https://feeds.example.net/plain.xml')
      plain = Html2rss::Url.from_absolute('http://feeds.example.net/plain.xml')

      expect { policy.validate_request!(url: upgraded, origin_url:, relation:, advertisement:) }.not_to raise_error
      expect { policy.validate_request!(url: plain, origin_url:, relation:, advertisement:) }
        .to raise_error(Html2rss::RequestService::UnsupportedUrlScheme)
    end

    context 'when the URL is not among the advertised feeds' do
      let(:url) { Html2rss::Url.from_absolute('https://feeds.example.net/other.xml') }

      it 'denies the cross-origin follow-up' do
        expect { validate_request! }.to raise_error(Html2rss::RequestService::CrossOriginFollowUpDenied, /other\.xml/)
      end
    end

    context 'when the relation is not :advertised_feed' do
      let(:relation) { :auto_source }

      it 'ignores the proof and denies the cross-origin follow-up' do
        expect { validate_request! }.to raise_error(Html2rss::RequestService::CrossOriginFollowUpDenied)
      end
    end

    context 'when the proof is not a FeedAdvertisement' do
      let(:advertisement) { Data.define(:page_url).new(page_url: origin_url) }

      it 'denies the cross-origin follow-up' do
        expect { validate_request! }.to raise_error(Html2rss::RequestService::CrossOriginFollowUpDenied)
      end
    end

    context 'when no advertisement proves the URL' do
      let(:advertisement) { nil }

      it 'denies the cross-origin follow-up' do
        expect { validate_request! }.to raise_error(Html2rss::RequestService::CrossOriginFollowUpDenied)
      end
    end

    context 'when the proof was copied around its builder (unfrozen)' do
      let(:advertisement) do
        proof = Html2rss::RequestService::FeedAdvertisement.from_document(Nokogiri::HTML5(head), page_url:)
        Marshal.load(Marshal.dump(proof))
      end

      it 'denies the cross-origin follow-up' do
        expect { validate_request! }.to raise_error(Html2rss::RequestService::CrossOriginFollowUpDenied)
      end
    end

    context 'when the advertisement belongs to another page origin' do
      let(:page_url) { Html2rss::Url.from_absolute('https://example.net/news/') }

      it 'denies the cross-origin follow-up' do
        expect { validate_request! }.to raise_error(Html2rss::RequestService::CrossOriginFollowUpDenied)
      end
    end

    context 'when the advertised host resolves to a private address' do
      let(:resolved_ip) { '10.0.0.7' }

      it 'denies the request' do
        expect do
          validate_request!
        end.to raise_error(Html2rss::RequestService::PrivateNetworkDenied, /feeds\.example\.net/)
      end
    end

    context 'when the advertised feed is a loopback literal' do
      let(:url) { Html2rss::Url.from_absolute('https://127.0.0.1/feed.xml') }

      it 'denies the request' do
        expect { validate_request! }.to raise_error(Html2rss::RequestService::PrivateNetworkDenied)
      end
    end

    context 'when the advertised feed is a denylisted metadata host' do
      let(:url) { Html2rss::Url.from_absolute('https://metadata.google.internal/feed.xml') }

      it 'denies the request before DNS' do
        expect { validate_request! }.to raise_error(Html2rss::RequestService::PrivateNetworkDenied)
      end
    end
  end

  describe '#validate_redirect!' do # rubocop:disable RSpec/RepeatedExampleGroupDescription
    subject(:validate_redirect!) do
      policy.validate_redirect!(from_url: url, to_url:, origin_url:, relation:, advertisement:)
    end

    include_context 'with a page advertising feeds'

    let(:url) { Html2rss::Url.from_absolute('https://feeds.example.net/show.xml') }
    let(:to_url) { Html2rss::Url.from_absolute('https://cdn.example.net/show.xml') }

    it 'follows a hop to another public https host' do
      expect { validate_redirect! }.not_to raise_error
    end

    context 'when the hop resolves to a private address' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:resolved_ip) { '192.168.1.10' }

      it 'denies the hop' do
        expect do
          validate_redirect!
        end.to raise_error(Html2rss::RequestService::PrivateNetworkDenied, /cdn\.example\.net/)
      end
    end

    context 'when the hop targets localhost' do
      let(:to_url) { Html2rss::Url.from_absolute('https://localhost/feed.xml') }

      it 'denies the hop' do
        expect { validate_redirect! }.to raise_error(Html2rss::RequestService::PrivateNetworkDenied)
      end
    end

    context 'when the hop downgrades to http' do
      let(:to_url) { Html2rss::Url.from_absolute('http://cdn.example.net/show.xml') }

      it 'denies the hop and carries the https form of the target as retry_url', :aggregate_failures do
        expect { validate_redirect! }.to raise_error(Html2rss::RequestService::UnsupportedUrlScheme) do |error|
          expect(error.diagnostics).to include(retry_url: 'https://cdn.example.net/show.xml')
        end
      end
    end

    context 'when an http page feed chain hops to another host over http' do
      let(:origin_url) { Html2rss::Url.from_absolute('http://example.com/') }
      let(:url) { Html2rss::Url.from_absolute('http://example.com/feed.xml') }
      let(:to_url) { Html2rss::Url.from_absolute('http://cdn.example.net/show.xml') }

      it 'denies the plain-http cross-origin hop' do
        expect { validate_redirect! }.to raise_error(Html2rss::RequestService::CrossOriginFollowUpDenied)
      end
    end

    context 'when an http page feed chain hops to another host over https' do
      let(:origin_url) { Html2rss::Url.from_absolute('http://example.com/') }
      let(:url) { Html2rss::Url.from_absolute('http://example.com/feed.xml') }

      it 'follows the hop' do
        expect { validate_redirect! }.not_to raise_error
      end
    end

    context 'when the relation is not :advertised_feed' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:relation) { :auto_source }

      it 'denies the cross-origin hop' do
        expect { validate_redirect! }.to raise_error(Html2rss::RequestService::CrossOriginFollowUpDenied)
      end
    end

    context 'when the advertisement belongs to another page origin' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:page_url) { Html2rss::Url.from_absolute('https://example.net/news/') }

      it 'denies the cross-origin hop' do
        expect { validate_redirect! }.to raise_error(Html2rss::RequestService::CrossOriginFollowUpDenied)
      end
    end
  end

  describe '#enforce_redirect_limit!' do
    subject(:policy) { described_class.new(max_redirects: 2) }

    it 'admits a chain up to max_redirects and rejects a longer one as a budget error', :aggregate_failures do
      expect { policy.enforce_redirect_limit!(2) }.not_to raise_error
      expect { policy.enforce_redirect_limit!(3) }
        .to raise_error(Html2rss::RequestService::RedirectLimitReached, /limit 2/) { |error|
          expect(error.kind).to eq(:budget)
        }
    end
  end

  describe '#attempt_timeout_seconds' do
    it 'adds the connect and read timeouts as a float' do
      expect(described_class.new(connect_timeout_seconds: 2,
                                 read_timeout_seconds: 3).attempt_timeout_seconds).to be(5.0)
    end
  end

  describe '#cache_key' do
    {
      allow_private_networks: true, max_redirects: 1, max_response_bytes: 10, max_decompressed_bytes: 10
    }.each do |option, value|
      it "differs when #{option} differs" do
        expect(described_class.new(option => value).cache_key).not_to eq(described_class.default.cache_key)
      end
    end

    it 'is equal for equal policies' do
      expect(described_class.new.cache_key).to eq(described_class.default.cache_key)
    end
  end
end
