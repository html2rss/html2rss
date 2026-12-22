# frozen_string_literal: true

RSpec.describe Html2rss::AutoSource::LinkDestination::PermalinkFamily do
  def urls(*paths) = paths.map { Html2rss::Url.from_absolute("https://example.com#{_1}") }
  def stray?(family, path) = family.stray?(urls(path).first)

  let(:id_paths) { (1..10).map { |n| "/news/story-number-#{n}-#{10_000_000 + n}" } }

  describe 'the id family' do
    let(:family) { described_class.of(urls(*id_paths)) }

    it 'flags a bare tail without the id and a link shallower than the family', :aggregate_failures do
      expect(stray?(family, '/news/editors')).to be(true)
      expect(stray?(family, '/blog')).to be(true)
      expect(stray?(family, id_paths.first)).to be(false)
    end

    it 'keeps an id-less long headline slug as deep as the family', :aggregate_failures do
      expect(stray?(family, '/features/the-long-read-on-x-and-y')).to be(false)
    end

    it 'flags a short category number and a year as no article id', :aggregate_failures do
      expect(stray?(family, '/section/topic-358')).to be(true)
      expect(stray?(family, '/topic-358-and-more-words')).to be(true)
      expect(stray?(family, '/special/2026')).to be(true)
    end

    it 'keeps a date path, amp and page tails of an id-bearing story', :aggregate_failures do
      expect(stray?(family, "#{id_paths.first}/amp")).to be(false)
      expect(stray?(family, "#{id_paths.first}/2")).to be(false)
      expect(stray?(family, '/2026/12/22/a-story-slug')).to be(false)
    end

    it 'does not read a YYYYMMDD date as an id', :aggregate_failures do
      expect(stray?(family, '/20261222')).to be(true)
      expect(stray?(family, '/20261222-year-in-review')).to be(true)
      expect(stray?(family, '/80261222')).to be(false)
    end

    it 'reads ids only at a token boundary of the segment', :aggregate_failures do
      expect(stray?(family, '/tel-5551234')).to be(false)
      expect(stray?(family, '/covid19-update-123456-live')).to be(true)
      expect(stray?(family, '/123456-leading-id')).to be(false)
    end

    it 'reads `~` tokens as ids, with or without a trailing slash', :aggregate_failures do
      paths = (1..9).map { |n| "/politics/some-headline-here~b#{n}c0ffee/" }
      tilde = described_class.of(urls(*paths, '/redactie/Special_Page/'))

      expect(stray?(tilde, '/redactie/page')).to be(true)
      expect(stray?(tilde, paths.first)).to be(false)
    end

    it 'does not form a family from a short list or a thin share', :aggregate_failures do
      short = described_class.of(urls(*id_paths.first(3), '/news/editors'))
      thin = described_class.of(urls(*id_paths.first(8), '/news/a', '/news/b', '/news/c'))

      expect(stray?(short, '/news/editors')).to be(false)
      expect(stray?(thin, '/news/a')).to be(false)
    end

    it 'keeps a short-slug article on a page without an id family' do
      family = described_class.of(urls(*(1..10).map { "/story-#{_1}" }, '/short-slug'))

      expect(stray?(family, '/short-slug')).to be(false)
    end
  end

  describe 'the directory family' do
    let(:paths) { (1..10).map { |n| "/news/article/slug#{n}" } }
    let(:family) { described_class.of(urls(*paths)) }

    it 'flags bare-tailed links above the directory most items share', :aggregate_failures do
      expect(stray?(family, '/news/247')).to be(true)
      expect(stray?(family, '/science')).to be(true)
      expect(stray?(family, paths.first)).to be(false)
    end

    it 'keeps a headline slug above the directory and a short slug beside it', :aggregate_failures do
      expect(stray?(family, '/news/a-real-headline-slug')).to be(false)
      expect(stray?(family, '/news/article/short-one')).to be(false)
    end

    it 'keeps a mixed-depth old post with a headline slug', :aggregate_failures do
      blog = described_class.of(urls(*(1..10).map { "/blog/2026/12/post-#{_1}-title-here" }))

      expect(stray?(blog, '/blog/old-post-about-things')).to be(false)
      expect(stray?(blog, '/blog')).to be(true)
    end

    it 'forms no family when the items spread over several directories' do
      spread = described_class.of(urls(*(1..10).map { "/section#{_1}/some-story" }))

      expect(stray?(spread, '/section1')).to be(false)
    end
  end
end
