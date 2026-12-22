# frozen_string_literal: true

module FeedTestHelpers
  def html_response(body, page_url: 'https://example.com/blog', content_type: 'text/html', status: 200)
    Html2rss::RequestService::Response.new(
      body:,
      url: Html2rss::Url.from_absolute(page_url),
      headers: { 'content-type' => content_type },
      status:
    )
  end

  # Baseline request slots the runtime policy reserves for a config hash.
  def baseline_request_slots(config_hash)
    Html2rss::FeedPipeline::RuntimePolicy.baseline_request_budget_for(Html2rss::Config.from_hash(config_hash))
  end

  # One listing page of story cards (plus one off-domain card Cleanup drops) at a path of example.com/news.
  def listing_page(names, path: '')
    cards = names.map do |name|
      "<article><h2><a href=\"/#{name}\">#{name.capitalize} story headline</a></h2>" \
        '<p>Summary text of the story that is long enough to count as a description.</p></article>'
    end
    off_domain = '<article><h2><a href="https://other.example/x">Elsewhere story headline</a></h2></article>'
    html_response("<html><body><main>#{cards.join}#{off_domain}</main></body></html>",
                  page_url: "https://example.com/news#{path}")
  end

  # Extracts an auto-source feed over +pages+, which the stubbed session's pager yields in order.
  def extract_listing_pages(pages, auto_source, session: nil, filters: nil)
    session ||= instance_double(Html2rss::RequestSession, page_responses: pages, max_requests: 10)
    hash = { channel: { url: 'https://example.com/news' }, auto_source:, filters: }.compact
    config = Html2rss::Config.from_hash(hash)
    Html2rss::FeedPipeline.new(config).extract(config:, response: pages.first, request_session: session)
  end

  # The enabled flags of the feed, WordPress, sitemap and schema scrapers plus the sitemap's kept min_priority,
  # one row per extracted page.
  def scraper_flags_per_page(pages, auto_source)
    rows = []
    allow(Html2rss::AutoSource).to receive(:new).and_wrap_original do |original, page, options, **kwargs|
      flags = %i[native_feed wordpress_api sitemap schema].map { |name| options.dig(:scraper, name, :enabled) }
      rows << [*flags, options.dig(:scraper, :sitemap, :min_priority)]
      original.call(page, options, **kwargs)
    end
    extract_listing_pages(pages, auto_source)
    rows
  end

  def feed_response(body:, content_type:, status: 200, url: 'https://example.com/feed')
    Html2rss::RequestService::Response.new(
      body:,
      headers: { 'content-type' => content_type },
      url: Html2rss::Url.from_absolute(url),
      status:
    )
  end

  # rubocop:disable-next Metrics/ParameterLists -- mock helper with default options
  def stub_outcome(response, articles:, admission_drops: {}, selected_strategy: nil, scrape_target: nil,
                   pages_read: 0, url: 'https://example.com/blog')
    target = scrape_target || Html2rss::FeedPipeline::ScrapeTarget.new(entry_url: url, effective_url: url)
    outcome = instance_double(
      Html2rss::FeedPipeline::PipelineOutcome,
      response:, articles:, admission_drops:, selected_strategy:, scrape_target: target, pages_read:
    )
    allow(Html2rss::FeedPipeline).to receive(:new)
      .and_return(instance_double(Html2rss::FeedPipeline, to_outcome: outcome))
    outcome
  end

  def assessment(surface_category:, articles_count:, admission_drops: {})
    Html2rss::AutoSource::Assessment.new(
      surface_category:,
      articles_count:,
      admission_drops:
    )
  end

  def scored_probe(url:, score:, articles_count:)
    Html2rss::AutoSource::EntryResolution::Probe::Scored.new(
      url: Html2rss::Url.from_absolute(url),
      score:,
      articles_count:,
      response: nil
    )
  end
  alias scored scored_probe

  def rss_channel_item(title:, url:, published: nil)
    instance_double(RSS::Rss::Channel::Item, title:, link: url, description: nil, pubDate: published)
  end
  alias rss_item rss_channel_item

  def classifier_for(*segments)
    Html2rss::AutoSource::LinkDestination::PathClassifier.new(segments)
  end

  def mock_session(*xml_bodies)
    session = instance_double(Html2rss::RequestSession)
    responses = xml_bodies.map { |xml| instance_double(Html2rss::RequestService::Response, body: xml) }
    allow(session).to receive(:follow_up).and_return(*responses)
    session
  end

  def mock_sitemap_response(xml)
    instance_double(Html2rss::RequestService::Response, body: xml)
  end

  def request_session_context(url: 'https://example.com/news', max_requests: 3)
    policy = Html2rss::RequestService::Policy.new(max_requests:)
    budget = Html2rss::RequestService::Budget.new(max_requests: policy.max_requests, total_timeout_seconds: 60)
    Html2rss::RequestService::Context.new(url:, headers: { 'User-Agent' => 'RSpec' }, policy:, budget:)
  end

  def quality_report_with(**overrides)
    metrics = { item_count: 4, unique_url_count: 4, junk_title_count: 0, short_title_count: 0, low_word_count: 0,
                dated_count: 4, thin_title_count: 0, median_title_length: 40 }
    Html2rss::Curation::Test::QualityReport.new(
      warnings: [], metrics: metrics.merge(overrides), native_feed: nil, defer_reason: nil
    )
  end
end
