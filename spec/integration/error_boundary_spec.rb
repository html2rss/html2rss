# frozen_string_literal: true

require 'spec_helper'

# The public error contract: a third-party failure at the transport or YAML edge leaves every public
# entry point as an Html2rss::Error with the original as +cause+ (or as a failure result), never raw.
RSpec.describe Html2rss do # rubocop:disable RSpec/SpecFilePathFormat -- one contract across the entry points
  url = 'https://example.com/news'
  config = { channel: { url: }, auto_source: {}, strategy: :default }

  entry_points = {
    feed: -> { described_class.feed(config) },
    feed_result: -> { described_class.feed_result(config) },
    scrape: -> { described_class.scrape(url, strategy: :default) },
    test: -> { described_class.test(config) },
    capture: -> { described_class.capture(url, strategy: :default) },
    inspect: -> { described_class.inspect(url, strategy: :default) },
    recon: -> { described_class.recon(url, strategy: :default) },
    validate: -> { described_class.validate(config) }
  }

  transport_failures = [
    Timeout::Error.new('slow'), Errno::ETIMEDOUT.new('connect'), SocketError.new('getaddrinfo'),
    EOFError.new('end of file reached'), Errno::ECONNREFUSED.new, OpenSSL::SSL::SSLError.new('handshake'),
    Zlib::DataError.new('incorrect header check'), HTTPX::Error.new('untyped httpx failure'),
    HTTPX::ConnectionError.new('refused')
  ]

  # Calls the entry point and returns what left it: nil (a result) or the raised exception.
  def escaped_from(call)
    call.call
    nil
  rescue Exception => error # rubocop:disable Lint/RescueException -- the spec observes everything that escapes
    error
  end

  entry_points.each do |name, call|
    transport_failures.each do |failure|
      it "#{name} turns a raw #{failure.class} into a core error with cause" do
        stub_request(:any, /example\.com/).to_raise(failure)
        escaped = escaped_from(call)

        expect(escaped).to be_nil.or(satisfy { |error| error.is_a?(Html2rss::Error) && error.cause.equal?(failure) })
      end
    end

    # A site-controlled redirect to an unparseable target: HTTPX's redirect follower raises URI::InvalidURIError.
    it "#{name} turns a redirect to an unparseable URL into a core error with cause" do
      stub_request(:any, /example\.com/).to_return(status: 302, headers: { 'Location' => 'http://[bad' })
      escaped = escaped_from(call)

      expect(escaped).to be_nil.or(satisfy { |error|
        error.is_a?(Html2rss::Error) && error.cause.is_a?(URI::InvalidURIError)
      })
    end
  end

  {
    validate: ->(yaml) { described_class.validate(yaml) },
    test: ->(yaml) { described_class.test(yaml) },
    feed: ->(yaml) { described_class.feed(Html2rss::Config.from_yaml(yaml)) }
  }.each do |name, call|
    it "#{name} turns a raw Psych error into a core error with cause" do
      escaped = escaped_from(-> { call.call("a: [\n") })

      expect(escaped).to be_nil.or(satisfy { |error|
        error.is_a?(Html2rss::Error) && error.cause.is_a?(Psych::Exception)
      })
    end
  end
end
