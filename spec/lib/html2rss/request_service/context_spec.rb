# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::RequestService::Context do
  describe '#initialize' do
    subject(:instance) { described_class.new(url:, headers:, request:, budget:) }

    let(:url) { 'http://www.example.com' }
    let(:headers) { {} }
    let(:request) { {} }
    let(:budget) { Html2rss::RequestService::Budget.new(max_requests: 1, total_timeout_seconds: 60) }

    context 'with a valid URL (String)' do
      it 'does not raise an error' do
        expect { instance }.not_to raise_error
      end

      it 'creates a valid context', :aggregate_failures do
        expect(instance.url).to be_a(Html2rss::Url)
        expect(instance.url.to_s).to eq('http://www.example.com/')
        expect(instance.headers).to eq({})
      end
    end

    context 'with a valid URL (Html2rss::Url)' do
      let(:url) { Html2rss::Url.from_absolute('http://example.com') }

      it 'does not raise an error' do
        expect { instance }.not_to raise_error
      end

      it 'creates a valid context', :aggregate_failures do
        expect(instance.url).to be_a(Html2rss::Url)
        expect(instance.url.to_s).to eq(url.to_s)
      end
    end

    context 'with custom headers' do
      let(:headers) { { 'User-Agent': 'Custom Agent' } }

      it 'normalizes and freezes headers with string keys', :aggregate_failures do
        expect(instance.headers).to eq('User-Agent' => 'Custom Agent')
        expect(instance.headers).to be_frozen
      end
    end

    context 'with botasaurus request configuration' do
      let(:request) do
        {
          'botasaurus' => {
            'execution_mode' => 'browser'
          }
        }
      end
      let(:expected_request) do
        {
          botasaurus: {
            execution_mode: 'browser'
          }
        }
      end

      it 'exposes the request options' do
        expect(instance).to have_attributes(
          request: expected_request
        )
      end
    end

    context 'with defaults only' do
      it 'defaults to frozen empty headers and request, an initial relation and the default policy',
         :aggregate_failures do
        expect(instance).to have_attributes(headers: {}, request: {}, relation: :initial)
        expect(instance.headers).to be_frozen
        expect(instance.request).to be_frozen
        expect(instance.policy).to be_a(Html2rss::RequestService::Policy)
        expect(instance.budget).to equal(budget)
      end

      it 'uses the request url as its own origin' do
        expect(instance.origin_url).to eq(instance.url)
      end
    end

    context 'with a string origin url' do
      subject(:instance) { described_class.new(url:, budget:, origin_url: 'http://origin.example.com') }

      it 'normalizes it to an Html2rss::Url' do
        expect(instance.origin_url).to be_a(Html2rss::Url).and have_attributes(host: 'origin.example.com')
      end
    end

    context 'with an explicit relation' do
      subject(:instance) { described_class.new(url:, budget:, relation: :pagination) }

      it 'keeps the relation' do
        expect(instance.relation).to eq(:pagination)
      end
    end

    context 'with a feed advertisement' do
      subject(:instance) { described_class.new(url:, budget:, relation: :advertised_feed, advertisement:) }

      let(:advertisement) do
        Html2rss::RequestService::FeedAdvertisement.from_document(Nokogiri::HTML5('<head></head>'), page_url: url)
      end

      it 'keeps the advertisement' do
        expect(instance.advertisement).to equal(advertisement)
      end
    end

    it 'carries no advertisement by default' do
      expect(instance.advertisement).to be_nil
    end

    # A kept ID still passes the scraper rule (botasaurus-scrape-api infra/request_id.py) once composed.
    ['web-1a2b', 'a', 'A.b_c-9', 'x' * 119].each do |valid|
      it "keeps the request ID #{valid[0, 12].inspect} (#{valid.length} chars)", :aggregate_failures do
        request_id = described_class.new(url:, budget:, request_id: valid).request_id

        expect(request_id).to eq(valid)
        expect("#{request_id}.#{'f' * 8}").to match(/\A(?!.*\.\.)[A-Za-z0-9._-]{1,128}\z/)
      end
    end

    it 'keeps a frozen copy of the request ID', :aggregate_failures do
      given = +'web-1'
      request_id = described_class.new(url:, budget:, request_id: given).request_id

      expect(request_id).to be_frozen
      expect(given).not_to be_frozen
    end

    it 'keeps a request ID given as a String subclass' do
      expect(described_class.new(url:, budget:, request_id: Class.new(String).new('web-1')).request_id).to eq('web-1')
    end

    [nil, '', 'x' * 120, 'a..b', 'ends.', 'has space', " padded\t", "line\nbreak", 'a/b', 'é', 42,
     (+"web\xFF").force_encoding(Encoding::UTF_8), 'web-1'.encode(Encoding::UTF_16LE)].each do |invalid|
      it "drops the request ID #{invalid.inspect[0, 16]}" do
        expect(described_class.new(url:, budget:, request_id: invalid).request_id).to be_nil
      end
    end

    context 'with a request that has non-string keys' do
      let(:request) { { 1 => 'x' } }

      it 'names the request in the error' do
        expect { instance }.to raise_error(Html2rss::InvalidOption, 'request must use string or symbol keys (found 1)')
      end
    end

    context 'when policy is explicitly nil' do
      subject(:instance) { described_class.new(url:, policy: nil, budget:) }

      it 'raises an argument error' do
        expect { instance }.to raise_error(Html2rss::RequestService::Context::InvalidError, 'policy must not be nil')
      end
    end

    context 'when budget is omitted' do
      subject(:instance) { described_class.new(url:) }

      it 'raises an argument error' do
        expect { instance }.to raise_error(Html2rss::RequestService::Context::InvalidError, 'budget is required')
      end
    end

    context 'when budget is explicitly nil' do
      subject(:instance) { described_class.new(url:, budget: nil) }

      it 'raises an argument error' do
        expect { instance }.to raise_error(Html2rss::RequestService::Context::InvalidError, 'budget must not be nil')
      end
    end
  end

  describe '.valid_request_id?' do
    it 'accepts an ID in the scraper-safe alphabet' do
      expect(described_class.valid_request_id?('abc-1.2_3')).to be(true)
    end

    it 'accepts a 119-character ID' do
      expect(described_class.valid_request_id?('x' * 119)).to be(true)
    end

    [nil, 42, 'a..b', 'abc.', 'x' * 120, 'ab c', "caf\u00e9", "\xFF".dup.force_encoding('UTF-8')].each do |invalid|
      it "rejects #{invalid.inspect[0, 24]}" do
        expect(described_class.valid_request_id?(invalid)).to be(false)
      end
    end
  end

  describe '#follow_up' do
    subject(:follow_up) { instance.follow_up(url: 'https://example.com/page/2', relation: :pagination) }

    let(:policy) { Html2rss::RequestService::Policy.new }
    let(:budget) { Html2rss::RequestService::Budget.new(max_requests: 2, total_timeout_seconds: 60) }
    let(:instance) do
      described_class.new(
        url: 'https://example.com',
        headers: { 'User-Agent' => 'Custom Agent' },
        request: {
          botasaurus: {
            execution_mode: 'browser'
          }
        },
        policy:,
        budget:
      )
    end

    it 'normalizes a credential origin given as a string' do
      context = described_class.new(url: 'https://example.com/b', credential_origin: 'https://example.com/a', policy:,
                                    budget:)

      expect(context.credential_origin).to eq(Html2rss::Url.from_absolute('https://example.com/a'))
    end

    it 'anchors caller headers on the configured URL by default' do
      expect(instance.credential_origin).to eq(Html2rss::Url.from_absolute('https://example.com'))
    end

    it 'keeps the credential origin whatever origin_url a follow-up names', :aggregate_failures do
      redirected = instance.follow_up(url: 'https://other.example.net/sitemap.xml', relation: :auto_source,
                                      origin_url: 'https://other.example.net/')

      expect(redirected.origin_url).to eq(Html2rss::Url.from_absolute('https://other.example.net/'))
      expect(redirected.credential_origin).to eq(instance.credential_origin)
    end

    it 'shares origin, policy, budget, and request settings with the derived context', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      expect(follow_up.origin_url).to eq(instance.origin_url)
      expect(follow_up.policy).to eq(policy)
      expect(follow_up.budget).to eq(budget)
      expect(follow_up.request).to eq(instance.request)
      expect(follow_up.relation).to eq(:pagination)
      expect(follow_up.headers).to eq(instance.headers)
    end

    it 'shares the caller request ID with the derived context' do
      context = described_class.new(url: 'https://example.com', policy:, budget:, request_id: 'web-1')

      expect(context.follow_up(url: 'https://example.com/page/2', relation: :pagination).request_id).to eq('web-1')
    end

    it 'carries no advertisement unless one is given' do
      expect(follow_up.advertisement).to be_nil
    end

    context 'when the page advertisement is supplied' do
      subject(:follow_up) do
        instance.follow_up(url: 'https://feeds.example.net/show.xml', relation: :advertised_feed, advertisement:)
      end

      let(:advertisement) do
        Html2rss::RequestService::FeedAdvertisement.from_document(Nokogiri::HTML5('<head></head>'),
                                                                  page_url: instance.url)
      end

      it 'passes it to the derived context' do
        expect(follow_up.advertisement).to equal(advertisement)
      end
    end

    context 'when an effective origin override is supplied' do
      subject(:follow_up) do
        instance.follow_up(
          url: 'https://redirected.example.com/page/2',
          relation: :pagination,
          origin_url: 'https://redirected.example.com/page/1'
        )
      end

      it 'uses the supplied origin url for follow-up policy checks' do
        expect(follow_up.origin_url.to_s).to eq('https://redirected.example.com/page/1')
      end
    end
  end
end
