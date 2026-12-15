# frozen_string_literal: true

# A suggested patch is a promise: applying it to the config and re-running the test clears the warning it fixes.
RSpec.describe 'Enhance warning suggestions' do # rubocop:disable RSpec/DescribeClass -- covers the test → patch → re-test loop
  def run_test(config) = Html2rss::Curation::Test.call(config, min_items: 1)

  def fixture(name) = File.expand_path("../fixtures/enhance_audit/#{name}", __dir__)

  def config_with(selectors)
    { channel: { title: 'Example', url: 'https://example.com/news', time_zone: 'UTC' }, selectors: }
  end

  def apply_patch(config, patch) = Html2rss::HashUtil.deep_merge(config, patch)

  before do
    allow(Html2rss::Syndication::Discovery).to receive(:native_feed_url).and_return(nil)
  end

  {
    'anchor_item.html' => {
      selectors: { items: { selector: 'div.item', enhance: true }, title: { selector: 'h3' },
                   url: { selector: 'a', extractor: 'href' } },
      warnings: %i[enhance_category_only_description enhance_image_only_description]
    },
    'no_op.html' => {
      selectors: { items: { selector: 'div.item', enhance: true }, title: { selector: '.title' },
                   url: { selector: '.url', extractor: 'href' }, description: { selector: '.desc' } },
      warnings: %i[enhance_no_op]
    }
  }.each do |name, setup|
    context "with #{name}" do
      before { stub_request_service(fixture(name), 'https://example.com/news', 'text/html') }

      let(:config) { config_with(setup.fetch(:selectors)) }

      it 'suggests the enhance-off patch, which clears the warnings on re-test', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one test → patch → re-test loop
        report = run_test(config).quality_report
        suggestions = report.to_h.fetch(:suggestions)

        expect(suggestions.keys).to match_array(setup.fetch(:warnings))
        retest = run_test(apply_patch(config, suggestions.values.first.first.fetch(:patch)))

        expect(retest).to have_attributes(success: true, item_count: 2)
        expect(retest.quality_report.warnings).not_to include(*setup.fetch(:warnings))
        expect(retest.quality_report.to_h).not_to have_key(:suggestions)
      end
    end
  end
end
