# frozen_string_literal: true

# A suggested patch is a promise: applying it to the config and re-running the test clears the warning it fixes.
RSpec.describe 'Selector warning suggestions' do # rubocop:disable RSpec/DescribeClass -- covers the test → patch → re-test loop
  def run_test(config) = Html2rss::Curation::Test.call(config, min_items: 1)

  def fixture(name) = File.expand_path("../fixtures/selector_suggestions/#{name}", __dir__)

  def config_with(selectors)
    { channel: { title: 'Example', url: 'https://example.com/news', time_zone: 'UTC' }, selectors: }
  end

  def apply_patch(config, patch) = Html2rss::HashUtil.deep_merge(config, patch)

  before do
    allow(Html2rss::Syndication::Discovery).to receive(:native_feed_url).and_return(nil)
  end

  {
    'a url selector that misses' => {
      fixture: 'missing_urls.html', code: :dropped_without_url, patch_key: :url,
      selectors: { items: { selector: 'div.entry', enhance: false }, title: { selector: 'h2' },
                   url: { selector: '.missing', extractor: 'href' } }
    },
    'short titles' => {
      fixture: 'short_titles.html', code: :short_titles, patch_key: :title,
      selectors: { items: { selector: 'div.entry', enhance: false }, title: { selector: '.tag' },
                   url: { selector: 'a.more', extractor: 'href' } }
    },
    'low word count titles' => {
      fixture: 'short_titles.html', code: :low_word_count, patch_key: :title,
      selectors: { items: { selector: 'div.entry', enhance: false }, title: { selector: 'a.more' },
                   url: { selector: 'a.more', extractor: 'href' } }
    },
    'duplicate urls' => {
      fixture: 'duplicate_urls.html', code: :duplicate_urls, patch_key: :url,
      selectors: { items: { selector: 'div.entry', enhance: false }, title: { selector: 'h2' }, id: { selector: 'h2' },
                   url: { selector: 'a.cat', extractor: 'href' } }
    },
    'run together titles' => {
      fixture: 'run_together.html', code: :run_together_titles, patch_key: :title,
      selectors: { items: { selector: 'div.entry', enhance: false }, title: { selector: '.tag' },
                   url: { selector: 'a.more', extractor: 'href' } }
    }
  }.each do |name, setup|
    context "with #{name}" do
      before { stub_request_service(fixture(setup.fetch(:fixture)), 'https://example.com/news', 'text/html') }

      let(:config) { config_with(setup.fetch(:selectors)) }
      let(:code) { setup.fetch(:code) }

      it 'suggests a patch that clears the warning on re-test', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one test → patch → re-test loop
        report = run_test(config).quality_report
        fix = report.to_h.dig(:suggestions, code)&.first

        expect(report.warnings).to include(code)
        expect(fix.fetch(:patch).fetch(:selectors).keys).to eq([setup.fetch(:patch_key)])
        retest = run_test(apply_patch(config, fix.fetch(:patch)))

        expect(retest).to have_attributes(success: true, item_count: 2)
        expect(retest.quality_report.warnings).not_to include(code)
      end
    end
  end

  {
    'no link inside the items' => {
      fixture: 'no_links.html', code: :dropped_without_url,
      selectors: { items: { selector: 'div.entry', enhance: false }, title: { selector: 'h2' },
                   url: { selector: '.missing', extractor: 'href' } }
    },
    'no distinct link inside the items' => {
      fixture: 'duplicate_urls_no_fix.html', code: :duplicate_urls,
      selectors: { items: { selector: 'div.entry', enhance: false }, title: { selector: 'h2' }, id: { selector: 'h2' },
                   url: { selector: 'a.cat', extractor: 'href' } }
    },
    'category links ahead of a shared hub link' => {
      fixture: 'duplicate_urls_hub.html', code: :duplicate_urls,
      selectors: { items: { selector: 'div.entry', enhance: false }, title: { selector: 'h2' }, id: { selector: 'h2' },
                   url: { selector: 'a.cat', extractor: 'href' } }
    },
    'no heading inside run together items' => {
      fixture: 'run_together_no_fix.html', code: :run_together_titles,
      selectors: { items: { selector: 'div.entry', enhance: false }, title: { selector: '.tag' },
                   url: { selector: 'a.more', extractor: 'href' } }
    },
    'no better title inside the items' => {
      fixture: 'short_titles_no_fix.html', code: :short_titles,
      selectors: { items: { selector: 'div.entry', enhance: false }, title: { selector: '.tag' },
                   url: { selector: 'a.more', extractor: 'href' } }
    }
  }.each do |name, setup|
    context "with #{name}" do
      before { stub_request_service(fixture(setup.fetch(:fixture)), 'https://example.com/news', 'text/html') }

      it 'warns without a suggestion', :aggregate_failures do
        report = run_test(config_with(setup.fetch(:selectors))).quality_report

        expect(report.warnings).to include(setup.fetch(:code))
        expect(report.to_h).not_to have_key(:suggestions)
      end
    end
  end
end
