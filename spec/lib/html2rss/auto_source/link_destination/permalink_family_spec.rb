# frozen_string_literal: true

RSpec.describe Html2rss::AutoSource::LinkDestination::PermalinkFamily do
  def urls(*paths) = paths.map { Html2rss::Url.from_absolute("https://example.com#{_1}") }

  let(:id_paths) { (1..10).map { |n| "/news/story-number-#{n}-#{10_000_000 + n}" } }

  describe '#stray?' do
    it 'flags links without the article id every other item carries', :aggregate_failures do
      family = described_class.of(urls(*id_paths, '/news/editors-blog'))

      expect(family.stray?(urls('/news/editors-blog').first)).to be(true)
      expect(family.stray?(urls(id_paths.first).first)).to be(false)
    end

    it 'flags a short category number and a year as no article id', :aggregate_failures do
      family = described_class.of(urls(*id_paths))

      expect(family.stray?(urls('/section/topic-358').first)).to be(true)
      expect(family.stray?(urls('/special/wrapped-2026').first)).to be(true)
    end

    it 'reads `~` tokens as ids, with or without a trailing slash', :aggregate_failures do
      paths = (1..9).map { |n| "/politics/some-headline-here~b#{n}c0ffee/" }
      family = described_class.of(urls(*paths, '/redactie/Special_Page/'))

      expect(family.stray?(urls('/redactie/Special_Page/').first)).to be(true)
      expect(family.stray?(urls(paths.first).first)).to be(false)
    end

    it 'keeps a short-slug article on a page without an id family' do
      family = described_class.of(urls(*(1..10).map { "/story-#{_1}" }, '/short-slug'))

      expect(family.stray?(urls('/short-slug').first)).to be(false)
    end

    it 'does not form a family from a short list' do
      family = described_class.of(urls(*id_paths.first(3), '/news/editors-blog'))

      expect(family.stray?(urls('/news/editors-blog').first)).to be(false)
    end

    it 'does not form a family when a fifth of the items lack an id' do
      family = described_class.of(urls(*id_paths.first(8), '/news/a-page', '/news/b-page', '/news/c-page'))

      expect(family.stray?(urls('/news/a-page').first)).to be(false)
    end
  end
end
