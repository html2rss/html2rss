# frozen_string_literal: true

# rubocop:disable RSpec/ExampleLength

require 'spec_helper'

RSpec.describe Html2rss::Syndication::Parser do
  describe '.parse' do
    let(:json_body) do
      '{"version": "https://jsonfeed.org/version/1.1", "authors": [{"name": "Ada"}], "items": ' \
        '[{"id": "1", "url": "https://example.com/1", "title": "One", "content_text": "Hi", "tags": ["t"], ' \
        '"image": "https://example.com/i.jpg"}]}'
    end

    it 'parses RSS 2.0 items into article hashes', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0">
          <channel>
            <title>Channel</title>
            <link>https://example.com/</link>
            <description>Desc</description>
            <item>
              <title>First</title>
              <link>https://example.com/posts/1</link>
              <description>Hello</description>
              <guid>post-1</guid>
              <pubDate>Mon, 01 Jan 2024 12:00:00 GMT</pubDate>
              <author>Ada</author>
              <category>News</category>
            </item>
          </channel>
        </rss>
      XML

      articles = described_class.parse(body).articles

      expect(articles.size).to eq(1)
      expect(articles.first).to include(
        id: 'post-1',
        title: 'First',
        description: 'Hello',
        author: 'Ada',
        categories: ['News']
      )
      expect(articles.first[:url].to_s).to eq('https://example.com/posts/1')
    end

    it 'gives an item with several image sizes one image in its description', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/">
          <channel><title>Channel</title><link>https://example.com/</link><description>Desc</description>
            <item>
              <title>Harbor</title><link>https://example.com/posts/1</link><description>Hello</description>
              <media:group>
                <media:content url="https://example.com/i/s.jpg" medium="image"/>
                <media:content url="https://example.com/i/m.jpg" medium="image"/>
                <media:content url="https://example.com/i/l.jpg" medium="image"/>
              </media:group>
            </item>
          </channel>
        </rss>
      XML

      article = Html2rss::Article.new(**described_class.parse(body).articles.first)
      description = Nokogiri::HTML5.fragment(Html2rss::FeedBuilder::ItemPresentation.description_for(article))

      expect(article.enclosures.size).to eq(3)
      expect(description.css('img').map { _1['src'] }).to eq(['https://example.com/i/s.jpg'])
    end

    it 'adds no image to a description that already embeds it' do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/">
          <channel><title>Channel</title><link>https://example.com/</link><description>Desc</description>
            <item>
              <title>Harbor</title><link>https://example.com/posts/1</link>
              <description><![CDATA[<p><img src="https://example.com/i/hero.jpg"> Hello</p>]]></description>
              <media:content url="https://example.com/i/hero.jpg" medium="image"/>
            </item>
          </channel>
        </rss>
      XML

      article = Html2rss::Article.new(**described_class.parse(body).articles.first)
      description = Html2rss::FeedBuilder::ItemPresentation.description_for(article)

      expect(Nokogiri::HTML5.fragment(description).css('img').size).to eq(1)
    end

    it 'unwraps a CDATA section leaked through escaped Atom content' do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom"><title>Feed</title>
          <entry><id>urn:example:1</id><title>Harbor</title><link href="https://example.com/posts/1"/>
            <content mode="escaped">&lt;![CDATA[ &lt;p&gt;Hello&lt;/p&gt;]]&gt;</content></entry>
        </feed>
      XML

      expect(described_class.parse(body).articles.first[:description]).to eq('<p>Hello</p>')
    end

    it 'keeps a description that only ends like a CDATA section' do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>Channel</title><link>https://example.com/</link><description>D</description>
          <item><title>Harbor</title><link>https://example.com/posts/1</link><description>a ]]&gt;</description></item>
        </channel></rss>
      XML

      expect(described_class.parse(body).articles.first[:description]).to eq('a ]]>')
    end

    it 'keeps a description that only starts like a CDATA section' do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>Channel</title><link>https://example.com/</link><description>D</description>
          <item><title>Harbor</title><link>https://example.com/posts/1</link><description>&lt;![CDATA[ a</description></item>
        </channel></rss>
      XML

      expect(described_class.parse(body).articles.first[:description]).to eq('<![CDATA[ a')
    end

    it 'unwraps a leaked CDATA section surrounded by whitespace' do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>Channel</title><link>https://example.com/</link><description>D</description>
          <item><title>Harbor</title><link>https://example.com/posts/1</link><description>
            &lt;![CDATA[a]]&gt;
          </description></item>
        </channel></rss>
      XML

      expect(described_class.parse(body).articles.first[:description]).to eq('a')
    end

    it 'drops a leaked CDATA section with no content' do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>Channel</title><link>https://example.com/</link><description>D</description>
          <item><title>Harbor</title><link>https://example.com/posts/1</link><description>&lt;![CDATA[ ]]&gt;</description></item>
        </channel></rss>
      XML

      expect(described_class.parse(body).articles.first).not_to have_key(:description)
    end

    it 'parses Atom entries into article hashes', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry>
            <id>urn:example:1</id>
            <title>Entry</title>
            <link href="https://example.com/e/1" rel="alternate"/>
            <summary>Summary</summary>
            <updated>2024-02-01T00:00:00Z</updated>
            <author><name>Bea</name></author>
            <category term="Release"/>
          </entry>
        </feed>
      XML

      articles = described_class.parse(body).articles

      expect(articles.size).to eq(1)
      expect(articles.first).to include(
        id: 'urn:example:1',
        title: 'Entry',
        description: 'Summary',
        author: 'Bea',
        categories: ['Release']
      )
      expect(articles.first[:url].to_s).to eq('https://example.com/e/1')
    end

    it 'omits the author of an Atom entry whose name and email are blank' do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry>
            <id>urn:example:1</id>
            <title>Entry</title>
            <link href="https://example.com/e/1"/>
            <author><name> </name><email> </email></author>
          </entry>
        </feed>
      XML

      expect(described_class.parse(body).articles.first).not_to have_key(:author)
    end

    it 'returns an empty array for unparseable bodies' do
      expect(described_class.parse('not xml at all <<<').articles).to eq([])
    end

    it 'returns an empty array for a missing body' do
      expect(described_class.parse(nil).articles).to eq([])
    end

    it 'returns an empty array for a document that is neither RSS nor Atom' do
      expect(described_class.parse('<html><body><p>Hello</p></body></html>').articles).to eq([])
    end

    it 'logs a structured warning when the body cannot be parsed' do
      allow(Html2rss::Log).to receive(:warn)

      described_class.parse('not xml at all <<<').articles

      expect(Html2rss::Log).to have_received(:warn).with(
        satisfy do |payload|
          event = JSON.parse(payload)
          event['event_name'] == 'syndication.parse_failed' &&
            event['error_class'] == 'RSS::NotWellFormedError' &&
            event['message'].match?(/\ASyndication::Parser: failed to parse feed \(RSS::NotWellFormedError: .+\)\z/m)
        end
      )
    end

    it 'takes an http(s) rdf:about as the URL of an RSS 1.0 (RDF) item without a usable link' do
      body = <<~XML
        <?xml version="1.0"?>
        <rdf:RDF xmlns="http://purl.org/rss/1.0/" xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <channel rdf:about="https://example.com/"><title>C</title><link>https://example.com/</link><description>d</description></channel>
          <item rdf:about="https://example.com/a"><title>A</title><link></link></item>
          <item rdf:about="urn:example:b"><title>B</title><link></link></item>
        </rdf:RDF>
      XML

      expect(described_class.parse(body).articles.map { _1[:url].to_s }).to eq(%w[https://example.com/a])
    end

    it 'falls back to the link as id for RSS 1.0 (RDF) items without rdf:about' do
      body = <<~XML
        <?xml version="1.0"?>
        <rdf:RDF xmlns="http://purl.org/rss/1.0/" xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <channel rdf:about="https://example.com/"><title>C</title><link>https://example.com/</link><description>d</description></channel>
          <item><title>A</title><link>https://example.com/a</link></item>
        </rdf:RDF>
      XML

      expect(described_class.parse(body).articles.first[:id]).to eq('https://example.com/a')
    end

    it 'resolves a relative RSS 1.0 (RDF) item link against the feed URL' do
      body = <<~XML
        <?xml version="1.0"?>
        <rdf:RDF xmlns="http://purl.org/rss/1.0/" xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <channel rdf:about="https://example.com/"><title>C</title><link>https://example.com/</link><description>d</description></channel>
          <item><title>A</title><link>/posts/a</link></item>
        </rdf:RDF>
      XML

      expect(described_class.parse(body, base_url: 'https://example.com/feed.rdf').articles.first[:url].to_s)
        .to eq('https://example.com/posts/a')
    end

    it 'carries RSS 1.0 (RDF) item media files' do
      body = <<~XML
        <?xml version="1.0"?>
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns="http://purl.org/rss/1.0/"
                 xmlns:media="http://search.yahoo.com/mrss/">
          <channel rdf:about="https://example.com/"><title>C</title><link>https://example.com/</link>
            <description>d</description></channel>
          <item rdf:about="https://example.com/r/1"><title>Talk</title><link>https://example.com/r/1</link>
            <media:content url="https://example.com/r/1.mp3" type="audio/mpeg"/></item>
        </rdf:RDF>
      XML

      expect(described_class.parse(body).articles.first[:enclosures])
        .to eq([{ url: Html2rss::Url.from_absolute('https://example.com/r/1.mp3'), type: 'audio/mpeg' }])
    end

    it 'carries RSS 2.0 item media beside a channel extension element named item' do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0" xmlns:x="urn:example:x" xmlns:media="http://search.yahoo.com/mrss/"><channel>
          <title>C</title><link>https://example.com/</link><description>d</description><x:item>meta</x:item>
          <item><title>A</title><link>https://example.com/a</link>
            <media:content url="https://example.com/stream/1" medium="audio" fileSize="1000" duration="60"/></item>
        </channel></rss>
      XML

      expect(described_class.parse(body).articles.first[:enclosures])
        .to eq([{ url: Html2rss::Url.from_absolute('https://example.com/stream/1'), kind: :audio,
                  bytes_length: 1000, duration: 60 }])
    end

    it 'hands the feed URL to the item media reader for its log' do
      allow(Html2rss::Syndication::ItemMedia).to receive(:for_items).and_call_original
      body = '<rss version="2.0"><channel><title>C</title><item><link>https://example.com/a</link></item></channel></rss>'

      described_class.parse(body, base_url: 'https://example.com/feed.xml').articles

      expect(Html2rss::Syndication::ItemMedia).to have_received(:for_items)
        .with(body, count: 1, url: 'https://example.com/feed.xml')
    end

    it 'parses RSS 1.0 (RDF) items with Dublin Core fields', :aggregate_failures do
      body = File.read('spec/fixtures/syndication/rss1_dc_date.xml')

      articles = described_class.parse(body, base_url: 'https://example.com/').articles

      expect(articles.map { |article| article[:title] }).to eq(['First RDF post', 'Second RDF post'])
      expect(articles.first).to include(
        id: 'https://example.com/posts/1#item', description: 'Hello RDF', author: 'Ada', categories: ['News'],
        published_at: Time.utc(2024, 3, 1, 10)
      )
      expect(articles.last[:url].to_s).to eq('https://example.com/posts/2')
      expect(articles.last.keys).to contain_exactly(:id, :title, :url, :published_at, :categories)
    end

    it 'resolves relative RSS item links against base_url', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>C</title>
          <item><title>Relative</title><link>posts/1.html</link></item>
          <item><title>Rooted</title><link>/root/2.html</link></item>
        </channel></rss>
      XML

      articles = described_class.parse(body, base_url: 'https://example.com/blog/').articles

      expect(articles.map { |article| article[:url].to_s }).to eq(
        ['https://example.com/blog/posts/1.html', 'https://example.com/root/2.html']
      )
    end

    it 'drops items whose link is missing, blank, or relative without a base_url', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>C</title>
          <item><title>No link</title></item>
          <item><title>Blank link</title><link>   </link></item>
          <item><title>Relative</title><link>posts/2.html</link></item>
          <item><title>Kept</title><link>https://example.com/kept</link></item>
        </channel></rss>
      XML

      articles = described_class.parse(body).articles

      expect(articles.map { |article| article[:title] }).to eq(['Kept'])
    end

    it 'uses the article URL as id when the RSS guid is missing or blank', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>C</title>
          <item><title>No guid</title><link>https://example.com/a</link></item>
          <item><title>Blank guid</title><link>https://example.com/b</link><guid>   </guid></item>
        </channel></rss>
      XML

      ids = described_class.parse(body).articles.map { |article| article[:id] }

      expect(ids).to eq(%w[https://example.com/a https://example.com/b])
    end

    it 'omits absent optional RSS fields instead of emitting nil or empty values', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>C</title>
          <item><link>https://example.com/bare</link></item>
        </channel></rss>
      XML

      article = described_class.parse(body).articles.first

      expect(article.keys).to contain_exactly(:id, :url, :categories)
      expect(article).to include(id: 'https://example.com/bare', categories: [])
    end

    it 'strips surrounding whitespace from RSS text fields and drops whitespace-only ones', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>C</title>
          <item>
            <title>  Padded title  </title>
            <link>https://example.com/p</link>
            <description>   </description>
            <author>  Ada  </author>
            <guid>  g-1 </guid>
          </item>
        </channel></rss>
      XML

      article = described_class.parse(body).articles.first

      expect(article).to include(title: 'Padded title', author: 'Ada', id: 'g-1')
      expect(article).not_to have_key(:description)
    end

    it 'reads the author of an RSS 2.0 item from dc:creator when it has no author element' do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0" xmlns:dc="http://purl.org/dc/elements/1.1/"><channel><title>C</title>
          <item><title>T</title><link>https://example.com/p</link><dc:creator>Ada</dc:creator></item>
        </channel></rss>
      XML

      expect(described_class.parse(body).articles.first).to include(author: 'Ada')
    end

    it 'dates an Atom entry by dc:date only when it has neither published nor updated', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:dc="http://purl.org/dc/elements/1.1/"><title>F</title>
          <id>urn:f</id>
          <entry><title>Only dc</title><id>https://example.com/a</id><link href="https://example.com/a"/>
            <dc:date>2026-11-27T08:22:38Z</dc:date></entry>
          <entry><title>Updated wins</title><id>https://example.com/b</id><link href="https://example.com/b"/>
            <updated>2024-01-02T00:00:00Z</updated><dc:date>2026-11-27T08:22:38Z</dc:date></entry>
        </feed>
      XML

      dates = described_class.parse(body).articles.map { Time.parse(_1[:published_at].to_s).utc }
      expect(dates).to eq([Time.utc(2026, 11, 27, 8, 22, 38), Time.utc(2024, 1, 2)])
    end

    it 'reads published_at from the RSS pubDate' do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>C</title>
          <item><title>Dated</title><link>https://example.com/d</link><pubDate>Mon, 01 Jan 2024 12:00:00 GMT</pubDate></item>
        </channel></rss>
      XML

      expect(described_class.parse(body).articles.first[:published_at]).to eq(Time.utc(2024, 1, 1, 12))
    end

    it 'keeps only non-blank RSS category names', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>C</title>
          <item>
            <title>Tagged</title><link>https://example.com/t</link>
            <category>News</category><category>   </category><category>Tech</category>
          </item>
        </channel></rss>
      XML

      expect(described_class.parse(body).articles.first[:categories]).to eq(%w[News Tech])
    end

    it 'takes the Atom alternate link and skips an entry with only a self link', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry>
            <id>urn:example:alt</id>
            <title>Alt</title>
            <link rel="self" href="https://example.com/self/alt.atom"/>
            <link rel="alternate" href="https://example.com/e/alt"/>
          </entry>
          <entry>
            <id>urn:example:self</id>
            <title>Self only</title>
            <link rel="self" href="https://example.com/self/only.atom"/>
          </entry>
        </feed>
      XML

      urls = described_class.parse(body).articles.map { |article| article[:url].to_s }

      expect(urls).to eq(%w[https://example.com/e/alt])
    end

    it 'resolves relative Atom links against base_url and drops them without one', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry><id>urn:example:rel</id><title>Relative</title><link href="entries/3"/></entry>
        </feed>
      XML

      with_base = described_class.parse(body, base_url: 'https://example.com/blog/').articles
      without_base = described_class.parse(body).articles

      expect(with_base.first[:url].to_s).to eq('https://example.com/blog/entries/3')
      expect(without_base).to eq([])
    end

    it 'picks the first rel-less link over a later self link', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry><id>urn:example:order</id>
            <link rel="self" href="https://example.com/self/order.atom"/>
            <link href="https://example.com/plain"/>
            <link rel="alternate" href="https://example.com/alt/1"/>
            <link rel="alternate" href="https://example.com/alt/2"/>
          </entry>
        </feed>
      XML

      expect(described_class.parse(body).articles.first[:url].to_s).to eq('https://example.com/plain')
    end

    it 'treats a blank Atom href as no link', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry><id>urn:example:blank</id><link href="   "/></entry>
        </feed>
      XML

      expect(described_class.parse(body, base_url: 'https://example.com/').articles).to eq([])
    end

    it 'treats blank Atom id, title, and summary as absent', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry><id>   </id><title>   </title><link href="https://example.com/blank"/><summary>   </summary></entry>
        </feed>
      XML

      article = described_class.parse(body).articles.first

      expect(article[:id]).to eq('https://example.com/blank')
      expect(article.keys).to contain_exactly(:id, :url, :categories)
    end

    it 'uses the Atom author name alone and omits a blank email or an empty author', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry><id>urn:example:name</id><link href="https://example.com/name"/>
            <author><name>Ada</name></author></entry>
          <entry><id>urn:example:blank-mail</id><link href="https://example.com/bm"/>
            <author><name>   </name><email>   </email></author></entry>
          <entry><id>urn:example:empty</id><link href="https://example.com/empty"/>
            <author></author></entry>
        </feed>
      XML

      authors = described_class.parse(body).articles.map { |article| article[:author] }

      expect(authors).to eq(['Ada', nil, nil])
    end

    it 'drops Atom entries that carry no link, no http(s) id and no media file', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry><id>urn:example:nolink</id><title>No link</title></entry>
          <entry><id>tag:example.com,2026:2</id><title>Image only</title>
            <link rel="enclosure" type="image/jpeg" href="https://example.com/img/2.jpg"/></entry>
          <entry><id>https://example.com/entries/3</id><title>Id link</title></entry>
        </feed>
      XML

      expect(described_class.parse(body).articles.map { _1[:url].to_s }).to eq(%w[https://example.com/entries/3])
    end

    it 'gives a link-less RSS item its http(s) guid, else its first audio or video file', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>Show</title>
          <item><title>Guid</title><guid isPermaLink="false"> https://podhost.example.net/show/ep5 </guid>
            <enclosure url="https://media.example.net/5.mp3" type="audio/mpeg"/></item>
          <item><title>File</title><guid isPermaLink="false">show-ep4</guid>
            <enclosure url="https://media.example.net/4.jpg" type="image/jpeg"/>
            <enclosure url="media/4.mp4" type="video/mp4"/></item>
          <item><title>Ftp guid</title><guid>ftp://example.net/3</guid></item>
          <item><title>Relative guid</title><guid>ep2</guid></item>
        </channel></rss>
      XML

      articles = described_class.parse(body, base_url: 'https://feeds.example.net/show.xml').articles

      expect(articles.map { _1[:url].to_s }).to eq(%w[https://podhost.example.net/show/ep5
                                                      https://feeds.example.net/media/4.mp4])
      expect(articles.map { _1[:id] }).to eq(%w[https://podhost.example.net/show/ep5 show-ep4])
    end

    it 'takes no link, file or image that is no http(s) URL, so it never makes the item URL', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/"><channel><title>Show</title>
          <item><title>Script link</title><link>javascript:alert(1)</link><guid isPermaLink="false">e1</guid>
            <enclosure url="javascript:alert(1)//a.mp3" type="audio/mpeg"/>
            <media:content url="data:audio/mpeg;base64,AAAA" medium="audio"/>
            <media:content url="ftp://example.com/a.mp3" medium="audio"/>
            <enclosure url="https://media.example.net/1.mp3" type="audio/mpeg"/></item>
          <item><title>Ftp file</title><guid isPermaLink="false">e2</guid>
            <enclosure url="ftp://example.com/2.mp3" type="audio/mpeg"/></item>
        </channel></rss>
      XML

      articles = described_class.parse(body, base_url: 'https://feeds.example.net/show.xml').articles

      expect(articles.map { _1[:url].to_s }).to eq(%w[https://media.example.net/1.mp3])
      expect(articles.first[:enclosures].map { _1[:url].to_s }).to eq(%w[https://media.example.net/1.mp3])
    end

    it 'takes an Atom enclosure link as the URL only of an entry without another link', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry><id>urn:example:episode</id><title>Episode</title>
            <link rel="enclosure" type="audio/mpeg" length="12345" href="https://example.com/media/episode.mp3"/>
            <link rel="alternate" href="https://example.com/episodes/1"/></entry>
          <entry><id>urn:example:file</id><title>File only</title>
            <link rel="enclosure" type="audio/mpeg" href="https://example.com/media/file.mp3"/></entry>
        </feed>
      XML

      articles = described_class.parse(body).articles

      expect(articles.map { |article| article[:url].to_s }).to eq(%w[https://example.com/episodes/1
                                                                     https://example.com/media/file.mp3])
      expect(articles.first[:enclosures]).to eq([{ url: Html2rss::Url.from_absolute('https://example.com/media/episode.mp3'),
                                                   type: 'audio/mpeg', bytes_length: 12_345 }])
    end

    it 'carries RSS item enclosures and image, resolved against base_url', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
          <channel><title>Podcast</title>
            <item><title>Episode 1</title><link>https://example.com/episodes/1</link>
              <itunes:duration>45:00</itunes:duration><itunes:image href="art/1.jpg"/>
              <enclosure url="media/1.mp3" type="audio/mpeg" length="12345"/></item>
            <item><title>Post</title><link>https://example.com/posts/2</link></item>
          </channel>
        </rss>
      XML

      first, second = described_class.parse(body, base_url: 'https://example.com/feed.xml').articles

      expect(first).to include(image: Html2rss::Url.from_absolute('https://example.com/art/1.jpg'),
                               enclosures: [{ url: Html2rss::Url.from_absolute('https://example.com/media/1.mp3'),
                                              type: 'audio/mpeg', bytes_length: 12_345, duration: 2700 }])
      expect(second.keys).not_to include(:image, :enclosures)
    end

    it 'falls back to updated when Atom published is missing, and prefers published otherwise', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry><id>urn:example:u</id><link href="https://example.com/u"/><updated>2024-02-01T00:00:00Z</updated></entry>
          <entry><id>urn:example:p</id><link href="https://example.com/p"/>
            <published>2024-03-01T00:00:00Z</published><updated>2024-03-05T00:00:00Z</updated></entry>
        </feed>
      XML

      published = described_class.parse(body).articles.map { |article| article[:published_at] }

      expect(published).to eq([Time.utc(2024, 2, 1), Time.utc(2024, 3, 1)])
    end

    it 'prefers Atom content over summary and falls back to summary', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry><id>urn:example:c</id><link href="https://example.com/c"/>
            <summary>Short</summary><content type="text">Full body</content></entry>
          <entry><id>urn:example:s</id><link href="https://example.com/s"/><summary>Only summary</summary></entry>
        </feed>
      XML

      descriptions = described_class.parse(body).articles.map { |article| article[:description] }

      expect(descriptions).to eq(['Full body', 'Only summary'])
    end

    it 'omits a missing Atom title and a missing Atom id falls back to the URL', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry><link href="https://example.com/untitled"/></entry>
        </feed>
      XML

      article = described_class.parse(body).articles.first

      expect(article).not_to have_key(:title)
      expect(article[:id]).to eq('https://example.com/untitled')
    end

    it 'falls back to the Atom author email when the name is blank', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry><id>urn:example:mail</id><link href="https://example.com/m"/>
            <author><name>   </name><email>ada@example.com</email></author></entry>
          <entry><id>urn:example:none</id><link href="https://example.com/n"/></entry>
        </feed>
      XML

      authors = described_class.parse(body).articles.map { |article| article[:author] }

      expect(authors).to eq(['ada@example.com', nil])
      expect(described_class.parse(body).articles.last).not_to have_key(:author)
    end

    it 'keeps only non-blank Atom category terms' do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry><id>urn:example:cat</id><link href="https://example.com/cat"/>
            <category term="Release"/><category term="  "/></entry>
        </feed>
      XML

      expect(described_class.parse(body).articles.first[:categories]).to eq(['Release'])
    end

    it 'reads Atom text from content, not serialized XML', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Feed</title>
          <entry>
            <id>urn:example:xhtml</id>
            <title>Entry</title>
            <link href="https://example.com/e/xhtml" rel="alternate"/>
            <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml">Inner</div></content>
          </entry>
        </feed>
      XML

      article = described_class.parse(body).articles.first

      expect(article[:description]).to eq('<div xmlns="http://www.w3.org/1999/xhtml">Inner</div>')
      expect(article[:description]).not_to include('<content')
    end

    it 'reads the channel facts an RSS 2.0 podcast feed states', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
          <channel>
            <title>Show</title>
            <link>https://example.com/</link>
            <description>Desc</description>
            <managingEditor>editor@example.com (Editor Name)</managingEditor>
            <itunes:author> Show Host </itunes:author>
            <itunes:explicit>yes</itunes:explicit>
            <itunes:category text="Society &amp; Culture"><itunes:category text="Documentary"/></itunes:category>
            <itunes:category text="News"/>
            <item><title>Episode</title><link>https://example.com/1</link></item>
          </channel>
        </rss>
      XML

      channel = described_class.parse(body).channel

      expect(channel.author).to eq('Show Host')
      expect(channel.categories).to eq([['Society & Culture', 'Documentary'], ['News']])
      expect(channel.explicit).to be(true)
    end

    it 'falls back to the managingEditor name and leaves unstated facts unknown', :aggregate_failures do
      body = <<~XML
        <?xml version="1.0"?>
        <rss version="2.0">
          <channel>
            <title>Blog</title>
            <link>https://example.com/</link>
            <description>Desc</description>
            <managingEditor>editor@example.com (Editor Name)</managingEditor>
          </channel>
        </rss>
      XML

      expect(described_class.parse(body).channel).to eq(
        Html2rss::Syndication::ChannelFacts.new(author: 'Editor Name', categories: [], explicit: nil)
      )
    end

    it 'reads the Atom feed author as the channel author' do
      body = <<~XML
        <?xml version="1.0" encoding="utf-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Atom</title>
          <id>urn:example:feed</id>
          <updated>2024-01-01T00:00:00Z</updated>
          <author><name>Atom Author</name><email>atom@example.com</email></author>
        </feed>
      XML

      expect(described_class.parse(body).channel.author).to eq('Atom Author')
    end

    it 'states no channel facts for an RSS 1.0 feed or a document that fails to parse', :aggregate_failures do
      rdf = <<~XML
        <?xml version="1.0"?>
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns="http://purl.org/rss/1.0/">
          <channel rdf:about="https://example.com/"><title>RDF</title><link>https://example.com/</link>
            <description>Desc</description></channel>
        </rdf:RDF>
      XML

      expect(described_class.parse(rdf).channel).to be_nil
      expect(described_class.parse('not xml at all <<<')).to eq(Html2rss::Syndication::Feed::NONE)
    end

    it 'parses items and channel facts', :aggregate_failures do
      feed = described_class.parse(json_body)

      expect(feed.articles).to eq([{ id: '1', author: 'Ada', title: 'One', description: 'Hi', categories: ['t'],
                                     url: Html2rss::Url.from_absolute('https://example.com/1'),
                                     image: Html2rss::Url.from_absolute('https://example.com/i.jpg') }])
      expect(feed.channel.author).to eq('Ada')
    end

    it 'resolves relative item links against the base URL, whatever leads the body', :aggregate_failures do
      relative = %({"version": "https://jsonfeed.org/version/1", "items": [{"id": "1", "url": "/p/1"}]})
      feed = described_class.parse("\n #{relative}", base_url: 'https://example.com/feed.json')

      expect(feed.articles.first[:url].to_s).to eq('https://example.com/p/1')
    end

    it 'returns no feed for invalid JSON', :aggregate_failures do
      allow(Html2rss::Log).to receive(:event)

      expect(described_class.parse('{"version": ')).to eq(Html2rss::Syndication::Feed::NONE)
      expect(Html2rss::Log).to have_received(:event)
        .with(:warn, 'syndication.parse_failed', hash_including(error_class: 'JSON::ParserError'))
    end
  end

  describe '.parse_response' do
    let(:json_body) do
      '{"version": "https://jsonfeed.org/version/1.1", "authors": [{"name": "Ada"}], "items": ' \
        '[{"id": "1", "url": "https://example.com/1", "title": "One", "content_text": "Hi", "tags": ["t"], ' \
        '"image": "https://example.com/i.jpg"}]}'
    end

    it 'parses a syndication Response' do
      response = Html2rss::RequestService::Response.new(
        body: <<~XML,
          <?xml version="1.0"?>
          <rss version="2.0">
            <channel>
              <title>Channel</title>
              <link>https://example.com/</link>
              <description>d</description>
              <item>
                <title>Item</title>
                <link>https://example.com/i</link>
              </item>
            </channel>
          </rss>
        XML
        headers: { 'content-type' => 'application/rss+xml' },
        url: Html2rss::Url.from_absolute('https://example.com/feed.xml')
      )

      expect(described_class.parse_response(response).articles.first[:title]).to eq('Item')
    end

    it 'raises when the response is not a feed' do
      response = Html2rss::RequestService::Response.new(
        body: '<!DOCTYPE html><html></html>',
        headers: { 'content-type' => 'text/html' },
        url: Html2rss::Url.from_absolute('https://example.com/')
      )

      expect do
        described_class.parse_response(response).articles
      end.to raise_error(
        Html2rss::RequestService::UnsupportedResponseContentType, /syndication feed/
      )
    end

    it 'resolves relative item links against the response URL' do
      response = Html2rss::RequestService::Response.new(
        body: <<~XML,
          <?xml version="1.0"?>
          <rss version="2.0"><channel><title>C</title>
            <item><title>Relative</title><link>posts/1.html</link></item>
          </channel></rss>
        XML
        headers: { 'content-type' => 'application/rss+xml' },
        url: Html2rss::Url.from_absolute('https://example.com/blog/feed.xml')
      )

      expect(described_class.parse_response(response).articles.first[:url].to_s).to eq('https://example.com/blog/posts/1.html')
    end

    it 'reads a response by content type and rejects other JSON', :aggregate_failures do
      response = Html2rss::RequestService::Response.new(
        body: json_body, headers: { 'content-type' => 'application/feed+json' }, url: Html2rss::Url.from_absolute('https://example.com/f.json')
      )
      other = Html2rss::RequestService::Response.new(
        body: '{"a": 1}', headers: { 'content-type' => 'application/json' }, url: Html2rss::Url.from_absolute('https://example.com/f.json')
      )

      expect(described_class.parse_response(response).articles.size).to eq(1)
      expect { described_class.parse_response(other) }.to raise_error(Html2rss::RequestService::UnsupportedResponseContentType)
    end

    it 'trusts text/plain: a response served so is not read by its body', :aggregate_failures do
      response = Html2rss::RequestService::Response.new(
        body: json_body, headers: { 'content-type' => 'text/plain' }, url: Html2rss::Url.from_absolute('https://example.com/f')
      )

      expect { described_class.parse_response(response) }
        .to raise_error(Html2rss::RequestService::UnsupportedResponseContentType)
    end
  end
end

# rubocop:enable RSpec/ExampleLength
