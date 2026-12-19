# frozen_string_literal: true

# rubocop:disable RSpec/ExampleLength
require 'spec_helper'

RSpec.describe Html2rss::Syndication::JsonFeed do
  let(:fixtures) { File.expand_path('../../../fixtures/syndication', __dir__) }
  let(:with_authors) { File.read(File.join(fixtures, 'json_feed_1_1.json')) }
  let(:with_author) { File.read(File.join(fixtures, 'json_feed_1_0.json')) }
  let(:base) { 'https://example.com/feed.json' }

  describe 'Parser.parse of JSON Feed 1.1' do
    subject(:feed) { Html2rss::Syndication::Parser.parse(with_authors, base_url: base) }

    it 'maps the first item', :aggregate_failures do
      first = feed.articles.first
      expect(first).to include(id: 'post-1', title: 'First', description: '<p>Hello</p>', author: 'Ada',
                               categories: %w[News Tech], published_at: Time.utc(2024, 1, 1, 12))
      expect([first[:url], first[:image]].map(&:to_s)).to eq(%w[https://example.com/posts/1 https://example.com/img/1.jpg])
      expect(first[:enclosures].map { _1.merge(url: _1[:url].to_s) }).to eq(
        [{ url: 'https://example.com/a.mp3', type: 'audio/mpeg', bytes_length: 1234, duration: 90 }]
      )
    end

    it 'uses external_url, content_text, date_modified and banner_image when alone', :aggregate_failures do
      second = feed.articles.last
      expect(second[:url].to_s).to eq('https://other.example.com/2')
      expect(second).to include(description: 'Linked', published_at: Time.iso8601('2024-02-01T00:00:00+01:00'))
      expect(second[:image].to_s).to eq('https://example.com/banner.jpg')
    end

    it 'reads the channel author' do
      expect(feed.channel.author).to eq('Feed Author')
    end
  end

  describe 'Parser.parse of JSON Feed 1.0' do
    subject(:feed) { Html2rss::Syndication::Parser.parse(with_author, base_url: base) }

    it 'reads author, summary and skips an item without a link', :aggregate_failures do
      expect(feed.articles.size).to eq(1)
      expect(feed.articles.first).to include(author: 'Ada', description: 'Sum', id: '1')
      expect(feed.channel.author).to eq('Feed Author')
    end
  end

  describe 'failures' do
    before { allow(Html2rss::Log).to receive(:event) }

    it 'logs and returns no feed for invalid JSON', :aggregate_failures do
      expect(Html2rss::Syndication::Parser.parse('{"version": "https://jsonfeed.org/version/1.1", ')).to eq(
        Html2rss::Syndication::Feed::NONE
      )
      expect(Html2rss::Log).to have_received(:event).with(:warn, 'syndication.parse_failed',
                                                          hash_including(error_class: 'JSON::ParserError'))
    end

    it 'logs and returns no feed for a wrong version', :aggregate_failures do
      body = '{"version": "https://example.com/v1", "items": [{"id": "1", "url": "https://example.com/1"}]}'
      expect(Html2rss::Syndication::Parser.parse(body)).to eq(Html2rss::Syndication::Feed::NONE)
      expect(Html2rss::Log).to have_received(:event).with(:warn, 'syndication.parse_failed',
                                                          hash_including(message: /not a JSON Feed/))
    end

    it 'drops an unparsable date and non-object items', :aggregate_failures do
      body = JSON.generate(version: 'https://jsonfeed.org/version/1.1',
                           items: ['x', { id: '1', url: 'https://example.com/1', date_published: 'yesterday' }])
      articles = Html2rss::Syndication::Parser.parse(body).articles
      expect(articles.size).to eq(1)
      expect(articles.first).not_to have_key(:published_at)
    end
  end

  describe 'tolerance of malformed members' do
    def parse_item(item, **document)
      body = JSON.generate({ version: 'https://jsonfeed.org/version/1.1', items: [item], **document })
      Html2rss::Syndication::Parser.parse(body, base_url: base)
    end

    it 'skips non-object people, tags, attachments and falls through blank text and dates', :aggregate_failures do
      article = parse_item(
        {
          id: 'x', url: 'https://example.com/x', content_html: '  ', content_text: 'Text', summary: 'Sum',
          date_published: ' ', date_modified: '2024-03-01T00:00:00Z', authors: ['my name', {}, { name: 'Zed' }],
          author: 'str', tags: ['a', 1, nil, 'b'], image: ' ', banner_image: 'https://example.com/b.jpg',
          attachments: ['an url', { mime_type: 'audio/mpeg' }, { url: '/rel.mp3', mime_type: ' ' },
                        { url: 'https://example.com/a.mp3', mime_type: ' ' },
                        { url: 'https://example.com/lead.mp3', mime_type: ' audio/mpeg ' },
                        { url: 'https://example.com/a.mp3', mime_type: 'audio/ogg' }]
        }
      ).articles.first

      expect(article).to include(description: 'Text', author: 'Zed', categories: %w[a b],
                                 published_at: Time.utc(2024, 3, 1))
      expect(article[:image].to_s).to eq('https://example.com/b.jpg')
      expect(article[:enclosures].map { [_1[:url].to_s, _1[:type]] }).to eq(
        [['https://example.com/rel.mp3', nil], ['https://example.com/a.mp3', nil],
         ['https://example.com/lead.mp3', 'audio/mpeg']]
      )
    end

    it 'falls back to the 1.0 author, the id, and has no media or channel author when none are given',
       :aggregate_failures do
      feed = parse_item({ url: 'https://example.com/y', author: { name: 'Solo' }, authors: 'oops' }, authors: 'oops')
      article = feed.articles.first

      expect(article).to include(id: 'https://example.com/y', author: 'Solo')
      expect(article.keys).not_to include(:enclosures, :image, :description)
      expect(feed.channel.author).to be_nil
    end

    it 'reads the size of an attachment and nothing it lacks', :aggregate_failures do
      article = parse_item({ id: 'z', url: 'https://example.com/z',
                             attachments: [{ url: 'https://example.com/f.bin', size_in_bytes: '2048',
                                             duration_in_seconds: '90' }] })
                .articles.first

      files = article[:enclosures].map { |file| file.merge(url: file[:url].to_s) }
      expect(files).to eq([{ url: 'https://example.com/f.bin', bytes_length: 2048, duration: 90 }])
    end

    it 'returns no feed for a version that is not a string' do
      allow(Html2rss::Log).to receive(:event)
      body = '{"version": 1, "items": [{"id": "1", "url": "https://example.com/1"}]}'

      expect(Html2rss::Syndication::Parser.parse(body)).to eq(Html2rss::Syndication::Feed::NONE)
    end

    it 'returns no feed for a document without a version' do
      allow(Html2rss::Log).to receive(:event)

      expect(Html2rss::Syndication::Parser.parse('{"items": []}')).to eq(Html2rss::Syndication::Feed::NONE)
    end

    it 'gives an item without authors the feed authors, and keeps its own' do
      body = JSON.generate(version: 'https://jsonfeed.org/version/1.1', authors: [{ name: 'Feed' }],
                           items: [{ id: 'a', url: 'https://example.com/a' },
                                   { id: 'b', url: 'https://example.com/b', author: { name: 'Own' } }])

      expect(Html2rss::Syndication::Parser.parse(body).articles.map { _1[:author] }).to eq(%w[Feed Own])
    end

    it 'escapes plain text so markup characters survive', :aggregate_failures do
      articles = parse_item({ id: 'a', url: 'https://example.com/a', content_text: 'a < b & c' }).articles +
                 parse_item({ id: 'b', url: 'https://example.com/b', summary: '<i>x</i>' }).articles +
                 parse_item({ id: 'c', url: 'https://example.com/c', content_html: '<p>ok</p>',
                              content_text: 'a < b' }).articles

      expect(articles.map { _1[:description] }).to eq(['a &lt; b &amp; c', '&lt;i&gt;x&lt;/i&gt;', '<p>ok</p>'])
    end

    it 'returns no feed for invalid UTF-8 in a string' do
      allow(Html2rss::Log).to receive(:event)
      body = %({"version": "https://jsonfeed.org/version/1.1", "items": [{"id": "\xFF"}]}).b

      expect(Html2rss::Syndication::Parser.parse(body)).to eq(Html2rss::Syndication::Feed::NONE)
    end

    it 'has no articles without an items member' do
      body = '{"version": "https://jsonfeed.org/version/1.1"}'
      expect(Html2rss::Syndication::Parser.parse(body).articles).to eq([])
    end

    it 'ignores a non-array items member' do
      body = '{"version": "https://jsonfeed.org/version/1.1", "items": {"id": "1", "url": "https://example.com/1"}}'
      expect(Html2rss::Syndication::Parser.parse(body).articles).to eq([])
    end
  end

  describe 'Parser.parse_response' do
    def response(body, content_type) = feed_response(body:, content_type:, url: base)

    it 'reads a JSON Feed by content type', :aggregate_failures do
      feed = Html2rss::Syndication::Parser.parse_response(response(with_authors, 'application/feed+json'))
      expect(feed.articles.size).to eq(2)
    end

    it 'trusts text/plain: a JSON Feed served so is not read by its body' do
      expect { Html2rss::Syndication::Parser.parse_response(response(with_author, 'text/plain')) }
        .to raise_error(Html2rss::RequestService::UnsupportedResponseContentType)
    end

    it 'still rejects other JSON' do
      expect { Html2rss::Syndication::Parser.parse_response(response('{"a": 1}', 'application/json')) }
        .to raise_error(Html2rss::RequestService::UnsupportedResponseContentType)
    end

    it 'builds Article objects from a JSON Feed response', :aggregate_failures do
      feed = Html2rss::Syndication::Parser.parse_response(response(with_authors, 'application/json'))
      articles = feed.articles.map { |hash| Html2rss::Article.new(**hash) }
      expect(articles.map(&:title)).to eq(['First', nil])
    end
  end

  describe '.object_body?' do
    it 'reads a body starting with a brace after whitespace', :aggregate_failures do
      expect(described_class).to be_object_body("\n {}")
      expect(described_class).not_to be_object_body('<rss/>')
      expect(described_class).not_to be_object_body(nil)
    end
  end

  describe '.looks_like?' do
    it 'needs a JSON object naming a version', :aggregate_failures do
      expect(described_class).to be_looks_like(with_authors)
      expect(described_class).to be_looks_like('{"version":"https:\/\/jsonfeed.org\/version\/1.1"}')
      expect(described_class).to be_looks_like("\n  #{with_authors}")
      expect(described_class).not_to be_looks_like('<rss>https://jsonfeed.org/version/1</rss>')
      expect(described_class).not_to be_looks_like('{"a": 1}')
    end
  end
end
# rubocop:enable RSpec/ExampleLength
