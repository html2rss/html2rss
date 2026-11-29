# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Config::Filters do
  subject(:filters) { described_class.from_hash(hash) }

  let(:hash) do
    { exclude: [{ field: 'title', contains: 'Fakt des TAGES' }, { field: 'url', contains: '/NewsTicker/' }] }
  end
  let(:article) do
    ->(title, url) { Html2rss::Article.new(title:, url: Html2rss::Url.from_absolute(url), scraper: Object) }
  end

  describe '#exclude?' do
    it 'matches the title case-insensitively', :aggregate_failures do
      expect(filters.exclude?(article.call('Fakt des Tages: Wasser', 'https://example.com/a'))).to be true
      expect(filters.exclude?(article.call('fakt DES tages', 'https://example.com/a'))).to be true
    end

    it 'matches the url case-insensitively' do
      expect(filters.exclude?(article.call('Other', 'https://example.com/newsticker/1'))).to be true
    end

    it 'tests each rule against its own field only', :aggregate_failures do
      expect(filters.exclude?(article.call('Other', 'https://example.com/fakt-des-tages'))).to be false
      expect(filters.exclude?(article.call('newsticker', 'https://example.com/a'))).to be false
    end

    it 'keeps an article without a url that matches no rule' do
      expect(filters.exclude?(Html2rss::Article.new(title: 'Other', scraper: Object))).to be false
    end

    it 'keeps an untitled article that matches no rule' do
      expect(filters.exclude?(article.call(nil, 'https://example.com/a'))).to be false
    end

    it 'folds non-ASCII case' do
      filters = described_class.from_hash(exclude: [{ field: 'title', contains: 'ärger' }])

      expect(filters.exclude?(article.call('ÄRGER im Büro', 'https://example.com/a'))).to be true
    end

    it 'does not crash on a missing url' do
      expect(filters.exclude?(Html2rss::Article.new(title: 'Fakt des Tages', scraper: Object))).to be true
    end

    it 'excludes nothing without filters', :aggregate_failures do
      expect(described_class.from_hash(nil).exclude?(article.call('Fakt des Tages',
                                                                  'https://example.com/a'))).to be false
      expect(described_class.from_hash({}).exclude?(article.call('x', 'https://example.com/a'))).to be false
    end
  end

  describe '#apply' do
    it 'splits kept articles from the tally of excluded ones', :aggregate_failures do
      keep = article.call('Other', 'https://example.com/a')
      drop = article.call('Fakt des Tages', 'https://example.com/b')

      expect(filters.apply([keep, drop])).to eq([[keep], { 'excluded_by_filter' => 1 }])
      expect(filters.apply([keep])).to eq([[keep], {}])
    end
  end
end
