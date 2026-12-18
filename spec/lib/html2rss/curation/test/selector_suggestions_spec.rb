# frozen_string_literal: true

RSpec.describe Html2rss::Curation::Test::SelectorSuggestions do
  describe '.call' do
    def respond(name)
      body = File.read(File.expand_path("../../../../fixtures/selector_suggestions/#{name}", __dir__))
      Html2rss::RequestService::Response.new(body:, url: Html2rss::Url.from_absolute('https://example.com/news'),
                                             headers: { 'content-type': 'text/html' })
    end

    def suggest(fixture, warnings, selectors)
      described_class.call(warnings:, selectors:, response: respond(fixture), time_zone: 'UTC',
                           vocabulary: Html2rss::Vocabulary[nil])
    end

    let(:items) { { selector: 'div.entry', enhance: false } }
    let(:missing_url) { { items:, title: { selector: 'h2' }, url: { selector: '.missing', extractor: 'href' } } }
    let(:short_title) { { items:, title: { selector: '.tag' }, url: { selector: 'a.more', extractor: 'href' } } }

    it 'proposes the first link as the url when it yields URLs for the dropped items', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one fix, whole shape
      fixes = suggest('missing_urls.html', [:dropped_without_url], missing_url)

      expect(fixes.keys).to eq([:dropped_without_url])
      expect(fixes.fetch(:dropped_without_url)).to contain_exactly(
        patch: { selectors: { url: { selector: 'a[href]', extractor: 'href' } } },
        summary: 'Read each item URL from its first link: the current url selector misses items that carry one.'
      )
    end

    it 'proposes the first heading that clears each title warning, keyed by the warning', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- two fixes, whole shape
      fixes = suggest('short_titles.html', %i[short_titles low_word_count], short_title)

      expect(fixes.keys).to eq(%i[short_titles low_word_count])
      expect(fixes.fetch(:short_titles)).to contain_exactly(
        patch: { selectors: { title: { selector: 'h2' } } },
        summary: 'Read titles from h2: the current ones trigger short_titles.'
      )
    end

    it 'proposes a title for low_word_count when only the word rule fires' do
      selectors = { items:, title: { selector: 'a.more' }, url: { selector: 'a.more', extractor: 'href' } }

      expect(suggest('short_titles.html', [:low_word_count], selectors).fetch(:low_word_count).first)
        .to include(patch: { selectors: { title: { selector: 'h2' } } })
    end

    it 'proposes nothing when no candidate yields URLs for the dropped items' do
      expect(suggest('no_links.html', [:dropped_without_url], missing_url)).to eq({})
    end

    it 'proposes nothing when the candidate URLs repeat the one URL already read' do
      expect(suggest('same_urls.html', [:dropped_without_url], missing_url)).to eq({})
    end

    it 'proposes nothing when the candidate reads fewer distinct URLs than the config does' do
      expect(suggest('regressing_urls.html', [:dropped_without_url], missing_url)).to eq({})
    end

    it 'accepts a title candidate that also removes junk titles' do
      expect(suggest('junk_then_clean.html', [:short_titles], short_title).fetch(:short_titles).first)
        .to include(patch: { selectors: { title: { selector: 'h2' } } })
    end

    it 'rejects a title candidate that trades short titles for junk ones' do
      expect(suggest('junk_titles.html', [:short_titles], short_title)).to eq({})
    end

    it 'proposes nothing when the candidate swaps the read URLs for distinct wrong ones' do
      expect(suggest('wrong_first_links.html', [:dropped_without_url], missing_url)).to eq({})
    end

    it 'proposes nothing when the candidate hands the read URLs to other items' do
      expect(suggest('swapped_urls.html', [:dropped_without_url], missing_url)).to eq({})
    end

    it 'offers a url and a title fix together, each only for the warning asked about', :aggregate_failures do
      selectors = missing_url.merge(title: { selector: '.tag' })

      expect(suggest('url_and_title.html', %i[dropped_without_url short_titles], selectors).keys)
        .to eq(%i[dropped_without_url short_titles])
      expect(suggest('url_and_title.html', [:dropped_without_url], selectors).keys).to eq([:dropped_without_url])
    end

    it 'does not offer a url patch for a warning it was not asked about' do
      expect(suggest('missing_urls.html', [:duplicate_urls], missing_url)).to eq({})
    end

    it 'keeps a warning open when the candidate title still trips it', :aggregate_failures do
      fixes = suggest('one_word_headings.html', %i[short_titles low_word_count], short_title)

      expect(fixes.keys).to eq([:short_titles])
    end

    it 'stops trying candidates once every warning is cleared' do
      allow(Html2rss::Selectors).to receive(:new).and_call_original

      suggest('short_titles.html', %i[short_titles low_word_count], short_title)

      expect(Html2rss::Selectors).to have_received(:new).exactly(3).times
    end

    it 'rejects a title candidate that changes the items read' do # rubocop:disable RSpec/ExampleLength -- one stubbed engine
      allow(Html2rss::Selectors).to receive(:new).and_wrap_original do |original, *args, **kwargs|
        engine = original.call(*args, **kwargs)
        next engine if kwargs.dig(:selectors, :title, :selector) == '.tag'

        instance_double(Html2rss::Selectors, articles: engine.articles.first(1), admission_drops: {})
      end

      expect(suggest('short_titles.html', [:short_titles], short_title)).to eq({})
    end

    it 'rejects a title candidate that makes every title the same' do
      expect(suggest('same_headings.html', [:short_titles], short_title)).to eq({})
    end

    it 'rejects a title candidate that leaves an item without a title' do
      expect(suggest('partial_headings.html', [:short_titles], short_title)).to eq({})
    end

    it 'proposes nothing when the config yields no titles to improve' do
      selectors = short_title.merge(title: { selector: '.nothing' })

      expect(suggest('short_titles.html', [:short_titles], selectors)).to eq({})
    end

    it 'extracts only for warnings it can fix' do
      allow(Html2rss::Selectors).to receive(:new).and_call_original

      suggest('short_titles.html', %i[duplicate_urls], short_title)

      expect(Html2rss::Selectors).not_to have_received(:new)
    end

    it 'extracts the page with the config time zone and vocabulary' do
      allow(Html2rss::Selectors).to receive(:new).and_call_original

      suggest('short_titles.html', %i[short_titles], short_title)

      expect(Html2rss::Selectors).to have_received(:new)
        .with(anything, selectors: anything, time_zone: 'UTC', vocabulary: Html2rss::Vocabulary[nil]).at_least(:once)
    end

    it 'proposes nothing when no candidate title is usable' do
      expect(suggest('short_titles_no_fix.html', [:short_titles], short_title)).to eq({})
    end

    it 'proposes nothing when the title audit sees no problem to fix' do
      selectors = { items:, title: { selector: 'h2' }, url: { selector: 'a.more', extractor: 'href' } }

      expect(suggest('short_titles.html', [:short_titles], selectors)).to eq({})
    end

    it 'ignores warnings it has no fix for' do
      expect(suggest('short_titles.html', %i[duplicate_urls generic_titles], short_title)).to eq({})
    end

    it 'proposes nothing without selectors' do
      expect(suggest('short_titles.html', [:short_titles], nil)).to eq({})
    end
  end
end
