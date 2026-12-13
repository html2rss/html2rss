# frozen_string_literal: true

# Mutant binds examples from the described constant, so each error class gets its own top-level describe.
{
  Html2rss::InvalidOption => [:config, false],
  Html2rss::Url::InvalidUrlError => [:invalid_url, false],
  Html2rss::RequestService::UnknownStrategy => [:config, false],
  Html2rss::RequestService::InvalidUrl => [:invalid_url, false],
  Html2rss::RequestService::UnsupportedUrlScheme => [:invalid_url, false],
  Html2rss::RequestService::UnsupportedResponseContentType => [:upstream_status, false],
  Html2rss::RequestService::DeterministicHttpStatus => [:upstream_status, false],
  Html2rss::RequestService::RequestBudgetExceeded => [:budget, false],
  Html2rss::RequestService::PrivateNetworkDenied => [:blocked, false],
  Html2rss::RequestService::CrossOriginFollowUpDenied => [:blocked, false],
  Html2rss::RequestService::ResponseTooLarge => [:budget, false],
  Html2rss::RequestService::RedirectLimitReached => [:budget, false],
  Html2rss::RequestService::BlockedSurfaceDetected => [:blocked, false],
  Html2rss::RequestService::ConnectionFailed => [:connection, true],
  Html2rss::RequestService::MalformedResponse => [:upstream_status, false],
  Html2rss::RequestService::RequestTimedOut => [:timeout, true],
  Html2rss::RequestService::BotasaurusConfigurationError => [:environment, false],
  Html2rss::RequestService::BotasaurusConnectionFailed => [:connection, true],
  Html2rss::RequestService::BotasaurusServiceError => [:upstream_status, false],
  Html2rss::Config::InvalidConfig => [:config, false],
  Html2rss::Config::DynamicParams::ParamsMissing => [:config, false],
  Html2rss::Selectors::InvalidSelectorName => [:config, false],
  Html2rss::Selectors::PostProcessors::UnknownPostProcessorName => [:config, false],
  Html2rss::Selectors::PostProcessors::MissingOption => [:config, false],
  Html2rss::Selectors::PostProcessors::InvalidType => [:config, false],
  Html2rss::AutoSource::Scraper::NoScraperFound => [:empty, false],
  Html2rss::MCP::Server::HttpTransportUnavailable => [:environment, false]
}.each do |klass, (kind, retryable)|
  RSpec.describe klass do
    subject(:error) { described_class.new('boom') }

    it "is kind #{kind.inspect}, retryable #{retryable}, message unchanged", :aggregate_failures do
      expect(error.kind).to eq(kind)
      expect(error.retryable?).to be(retryable)
      expect(error.message).to eq('boom')
    end
  end
end

RSpec.describe Html2rss::RequestService do # rubocop:disable RSpec/SpecFilePathFormat
  it 'maps every RequestService error class' do
    classes = described_class.constants.map { |name| described_class.const_get(name) }
                             .select { |const| const.is_a?(Class) && const < Html2rss::Error }
    expect(classes.size).to eq(17)
  end
end
