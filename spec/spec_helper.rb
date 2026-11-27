# frozen_string_literal: true

require 'vcr'
require 'webmock/rspec'
require 'httpx/adapters/webmock'

Warning[:performance] = true if defined?(Warning) && Warning.respond_to?(:[])

if ENV['COVERAGE']
  require 'simplecov'

  SimpleCov.start do
    enable_coverage :branch

    add_filter '/spec/'

    minimum_coverage 95
    minimum_coverage_by_file 90

    add_group 'Config', 'lib/html2rss/config'
    add_group 'Request Service', 'lib/html2rss/request_service'
    add_group 'Auto Source', 'lib/html2rss/auto_source'
    add_group 'Selectors', 'lib/html2rss/selectors'
    add_group 'Feed Builder', 'lib/html2rss/feed_builder'
    add_group 'Html', 'lib/html2rss/html'
    add_group 'MCP', 'lib/html2rss/mcp'

    # Add multiple output formats
    formatter SimpleCov::Formatter::MultiFormatter.new([
                                                         SimpleCov::Formatter::HTMLFormatter,
                                                         SimpleCov::Formatter::SimpleFormatter
                                                       ])
  end
end

require 'html2rss'
require_relative 'support/cli_helpers'
require_relative 'support/scraper_probe'

# Load custom matchers and helpers
require_relative 'support/helpers/clock_helpers'
require_relative 'support/helpers/configuration_helpers'
require_relative 'support/helpers/extraction_helpers'
require_relative 'support/helpers/example_helpers'
require_relative 'support/helpers/fixture_helpers'
require_relative 'support/helpers/sst_test_helpers'
require_relative 'support/helpers/mcp_test_helpers'
require_relative 'support/helpers/feed_test_helpers'
require_relative 'support/helpers/thread_helpers'
require_relative 'support/helpers/redirect_hop_helpers'
require_relative 'support/property_testing'
require_relative 'support/network_generators'
require_relative 'support/text_generators'
require_relative 'support/article_generators'
require_relative 'support/rss_roundtrip'
require_relative 'support/tree_generators'

# Load shared examples
Dir.glob('**/*.rb', base: File.join(__dir__, 'support/shared_examples')).each do |f|
  require File.join(__dir__, 'support/shared_examples', f)
end

Zeitwerk::Loader.eager_load_all # flush all potential loading issues

RSpec.configure do |config|
  # Enable flags like --only-failures and --next-failure
  config.example_status_persistence_file_path = '.rspec_status'

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  config.include CliHelpers
  config.include FixtureHelpers
  config.include ClockHelpers
  config.include ExtractionHelpers
  config.include SstTestHelpers
  config.include McpTestHelpers
  config.include FeedTestHelpers
  config.include RedirectHopHelpers

  # The MCP server installs a process-wide response cache at start; never let it leak across examples.
  config.after { Html2rss::RequestService.response_cache = nil }
  # The auto chain's plain-fetch timeout memo is process-wide too; every example starts with an empty one.
  config.before { Html2rss::FeedPipeline::AutoStrategy::TIMEOUT_MEMO.clear }
  # Transient-retry backoff never sleeps in specs; examples that assert waits inject their own sleeper.
  config.before { stub_const('Html2rss::RequestService::HttpxStrategy::SLEEPER', ->(_seconds) {}) }

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end

  VCR.configure do |vcr_config|
    vcr_config.cassette_library_dir = 'spec/fixtures/vcr_cassettes'
    vcr_config.hook_into :webmock
  end
end
