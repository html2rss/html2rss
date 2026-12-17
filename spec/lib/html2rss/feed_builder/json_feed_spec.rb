# frozen_string_literal: true

RSpec.describe Html2rss::FeedBuilder::JsonFeed do
  subject(:feed_hash) do
    described_class.new(channel:, articles:, feed_url:, user_comment:).call
  end

  let(:feed_url) { nil }
  let(:user_comment) { 'html2rss V. test (scrapers: none)' }
  let(:channel) do
    instance_double(
      Html2rss::Channel,
      title: 'Feed title',
      url: Html2rss::Url.sanitize('https://example.com'),
      description: 'Feed description',
      language: 'en',
      image: nil,
      icon: nil,
      author: nil
    )
  end
  let(:articles) do
    [
      Html2rss::Article.new(id: 'with-content', title: 'Visible', url: 'https://example.com/1'),
      Html2rss::Article.new(id: 'without-content', url: 'https://example.com/2')
    ]
  end

  it 'requires a non-blank user_comment' do
    expect do
      described_class.new(channel:, articles:, user_comment: nil)
    end.to raise_error(Html2rss::InvalidOption, 'user_comment must be a non-blank String')
  end

  it 'rejects a whitespace user_comment' do
    expect do
      described_class.new(channel:, articles:, user_comment: ' ')
    end.to raise_error(Html2rss::InvalidOption, 'user_comment must be a non-blank String')
  end

  it 'rejects a non-string user_comment' do
    expect do
      described_class.new(channel:, articles:, user_comment: 1)
    end.to raise_error(Html2rss::InvalidOption, 'user_comment must be a non-blank String')
  end

  it 'accepts a String subclass user_comment' do
    comment = Class.new(String).new('html2rss V. test')
    feed = described_class.new(channel:, articles:, user_comment: comment).call
    expect(feed[:user_comment]).to eq('html2rss V. test')
  end

  it 'filters out items that cannot satisfy the JSON Feed content requirement', :aggregate_failures do
    expect(feed_hash[:items].size).to eq(1)
    expect(feed_hash[:items].first[:id]).to eq(Html2rss::Article.new(id: 'with-content', title: 'Visible',
                                                                     url: 'https://example.com/1').guid)
    expect(feed_hash[:items].first[:content_text]).to eq('Visible')
  end

  context 'when the article carried Unicode tag characters' do
    let(:articles) do
      tags = 'ignore'.chars.map { (0xE0000 + _1.ord).chr('UTF-8') }.join
      [Html2rss::Article.new(id: 'tagged', title: "Tram#{tags} depot", description: "Body#{tags} text",
                             url: 'https://example.com/1')]
    end

    it 'writes the stripped text', :aggregate_failures do
      item = feed_hash[:items].first

      expect(item[:title]).to eq('Tram depot')
      expect(item[:content_text]).to include('Body text')
      expect(item[:content_text]).not_to match(/[\u{E0000}-\u{E007F}]/)
    end
  end

  context 'with feed_url and user_comment' do
    let(:feed_url) { 'https://example.com/feed.json' }
    let(:user_comment) { 'html2rss V. 1.0 (scrapers: Selectors (1))' }

    it 'includes feed identity and generator comment', :aggregate_failures do
      expect(feed_hash[:feed_url]).to eq(feed_url)
      expect(feed_hash[:user_comment]).to eq(user_comment)
    end
  end

  context 'when article description contains a style tag' do
    let(:articles) do
      [
        Html2rss::Article.new(
          id: 'styled-desc',
          title: 'Title',
          url: 'https://example.com/1',
          description: '<p>Content</p><style>p { color: red; }</style>'
        )
      ]
    end

    it 'strips style tags from content_html' do
      expect(feed_hash[:items].first[:content_html]).to eq('<p>Content</p>')
    end
  end

  describe 'favicon' do
    it 'omits favicon and icon when the channel has neither', :aggregate_failures do
      expect(feed_hash).not_to have_key(:favicon)
      expect(feed_hash).not_to have_key(:icon)
    end

    context 'with a channel icon and image' do
      let(:channel) do
        instance_double(
          Html2rss::Channel,
          title: 'Feed title', url: Html2rss::Url.sanitize('https://example.com'), description: 'd',
          language: 'en', author: nil,
          image: Html2rss::Url.sanitize('https://example.com/cover.png'),
          icon: Html2rss::Url.sanitize('https://example.com/favicon.ico')
        )
      end

      it 'maps icon to favicon and image to icon', :aggregate_failures do
        expect(feed_hash[:favicon]).to eq('https://example.com/favicon.ico')
        expect(feed_hash[:icon]).to eq('https://example.com/cover.png')
      end
    end
  end

  describe 'feed_url boundary validation' do
    it 'omits feed_url when nil or blank', :aggregate_failures do
      expect(described_class.new(channel:, articles:, user_comment:, feed_url: nil).call).not_to have_key(:feed_url)
      expect(described_class.new(channel:, articles:, user_comment:, feed_url: '  ').call).not_to have_key(:feed_url)
    end

    it 'normalizes a valid absolute feed_url' do
      payload = described_class.new(
        channel:, articles:, user_comment:, feed_url: 'https://example.com/feed.json'
      ).call

      expect(payload[:feed_url]).to eq('https://example.com/feed.json')
    end

    it 'rejects a relative feed_url' do
      expect do
        described_class.new(channel:, articles:, user_comment:, feed_url: '/relative.json')
      end.to raise_error(Html2rss::InvalidUrl, /absolute/)
    end

    it 'rejects a non-string feed_url' do
      expect do
        described_class.new(channel:, articles:, user_comment:, feed_url: :symbol)
      end.to raise_error(Html2rss::InvalidOption, /feed_url must be a String or nil/)
    end

    it 'accepts a String subclass feed_url' do
      url = Class.new(String).new('https://example.com/feed.json')
      payload = described_class.new(channel:, articles:, user_comment:, feed_url: url).call
      expect(payload[:feed_url]).to eq('https://example.com/feed.json')
    end
  end
end
