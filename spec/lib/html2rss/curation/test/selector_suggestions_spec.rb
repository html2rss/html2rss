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
    let(:duplicate_url) do
      { items:, title: { selector: 'h2' }, id: { selector: 'h2' }, url: { selector: 'a.cat', extractor: 'href' } }
    end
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
      expect(suggest('missing_urls.html', [:generic_titles], missing_url)).to eq({})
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

    it 'proposes the first link for duplicate_urls when it reaches distinct URLs', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- one fix, whole shape
      fixes = suggest('duplicate_urls.html', [:duplicate_urls], duplicate_url)

      expect(fixes.keys).to eq([:duplicate_urls])
      expect(fixes.fetch(:duplicate_urls)).to contain_exactly(
        patch: { selectors: { url: { selector: 'a[href]', extractor: 'href' } } },
        summary: 'Read each item URL from its first link: the current url selector reads one URL for every item.'
      )
    end

    it 'proposes nothing for duplicate_urls when the first link repeats the URL' do
      expect(suggest('duplicate_urls_no_fix.html', [:duplicate_urls], duplicate_url)).to eq({})
    end

    context 'with a stubbed url candidate' do
      let(:read) { Struct.new(:title, :url) }

      def stub_candidate(articles)
        allow(Html2rss::Selectors).to receive(:new).and_wrap_original do |original, *args, **kwargs|
          engine = original.call(*args, **kwargs)
          next engine unless kwargs.dig(:selectors, :url, :selector) == 'a[href]'

          instance_double(Html2rss::Selectors, articles:, admission_drops: {})
        end
      end

      def titled(*names) = names.each_with_index.map { |name, index| read.new(name, "https://example.com/#{index}") }

      it 'proposes nothing for duplicate_urls when the candidate loses a baseline title' do
        stub_candidate(titled('Other One', 'Other Two'))

        expect(suggest('duplicate_urls.html', [:duplicate_urls], duplicate_url)).to eq({})
      end

      it 'accepts a duplicate_urls candidate that reads more than two distinct URLs' do
        stub_candidate(titled('Complete Title About The First Story', 'Complete Title About The Second Story', 'Third'))

        expect(suggest('duplicate_urls.html', [:duplicate_urls], duplicate_url).keys).to eq([:duplicate_urls])
      end

      it 'proposes nothing for duplicate_urls when the candidate reads a single URL for a config that read none' do
        stub_candidate(titled('Only One'))
        selectors = duplicate_url.merge(url: { selector: '.nothing', extractor: 'href' })

        expect(suggest('duplicate_urls.html', [:duplicate_urls], selectors)).to eq({})
      end
    end

    it 'extracts the url candidate once when dropped_without_url and duplicate_urls both fire', :aggregate_failures do
      allow(Html2rss::Selectors).to receive(:new).and_call_original

      fixes = suggest('missing_urls.html', %i[dropped_without_url duplicate_urls], missing_url)

      expect(fixes.keys).to eq(%i[dropped_without_url duplicate_urls])
      expect(Html2rss::Selectors).to have_received(:new).twice
    end

    it 'proposes the first heading that clears run_together_titles' do
      selectors = short_title

      expect(suggest('run_together.html', [:run_together_titles], selectors).fetch(:run_together_titles).first)
        .to include(patch: { selectors: { title: { selector: 'h2' } } })
    end

    it 'proposes nothing for run_together_titles without a heading' do
      expect(suggest('run_together_no_fix.html', [:run_together_titles], short_title)).to eq({})
    end

    it 'proposes nothing when the config yields no titles to improve' do
      selectors = short_title.merge(title: { selector: '.nothing' })

      expect(suggest('short_titles.html', [:short_titles], selectors)).to eq({})
    end

    it 'extracts only for warnings it can fix' do
      allow(Html2rss::Selectors).to receive(:new).and_call_original

      suggest('short_titles.html', %i[generic_titles], short_title)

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
      expect(suggest('short_titles.html', %i[generic_titles list_descriptions], short_title)).to eq({})
    end

    it 'proposes nothing without selectors' do
      expect(suggest('short_titles.html', [:short_titles], nil)).to eq({})
    end
  end
end
