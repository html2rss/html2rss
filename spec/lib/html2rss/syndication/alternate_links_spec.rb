# frozen_string_literal: true

# rubocop:disable RSpec/ExampleLength

RSpec.describe Html2rss::Syndication::AlternateLinks do
  def doc(html) = Nokogiri::HTML5(html)

  describe '.from_document' do
    it 'reads feed alternates anywhere with their titles, as case-insensitive tokens', :aggregate_failures do
      links = described_class.from_document(doc(<<~HTML))
        <head><link REL="Alternate" TYPE="APPLICATION/ATOM+XML; charset=utf-8" href=" /a " title=" A "></head>
        <body><link rel="home alternate" type="application/feed+json" href="/b.json"></body>
      HTML

      expect(links).to eq([described_class::Link.new(href: '/a', title: 'A', mime_type: 'application/atom+xml'),
                           described_class::Link.new(href: '/b.json', title: '', mime_type: 'application/feed+json')])
    end

    it 'takes application/json and application/rdf+xml only on alternate links', :aggregate_failures do
      links = described_class.from_document(doc(<<~HTML))
        <link rel="alternate" type="application/json" href="/j">
        <link rel="alternate" type="application/rdf+xml" href="/r">
        <link rel="stylesheet" type="application/json" href="/s">
        <link type="application/json" href="/n">
        <link rel="alternate" type="text/html" href="/h">
        <link rel="alternate" href="/untyped">
        <link rel="alternates" type="application/rss+xml" href="/not-alternate">
      HTML

      expect(links.map(&:href)).to eq(%w[/j /r])
    end

    it 'skips blank hrefs, comment feeds and REST endpoints', :aggregate_failures do
      links = described_class.from_document(doc(<<~HTML))
        <link rel="alternate" type="application/rss+xml" href=" ">
        <link rel="alternate" type="application/rss+xml" href="/Comments/feed">
        <link rel="alternate" type="application/rss+xml" title="Site Comments Feed" href="/x">
        <link rel="alternate" type="application/json" href="/wp-json/wp/v2/posts">
        <link rel="alternate" type="application/json" href="/?a=1&rest_route=/wp">
        <link rel="alternate" type="application/rss+xml" href="/uncommented">
        <link rel="alternate" type="application/rss+xml" href="/ok" class="comments" data-x="/wp-json/">
      HTML

      expect(links.map(&:href)).to eq(%w[/uncommented /ok])
    end
  end

  describe '.loose_hrefs' do
    it 'reads RSS/Atom/RDF-typed and feed-named alternates, skipping comment feeds', :aggregate_failures do
      doc = doc(<<~HTML)
        <LINK REL="Alternate" TYPE="application/atom+xml" HREF="/j">
        <link rel="alternate" type="application/rss+xml" href=" /r ">
        <link rel="alternate" type="application/atom+xml" href="/comments/atom">
        <link rel="alternate" type="application/rss+xml" title="Comments" href="/c">
        <link rel="alternate" type="text/html" href="/index.xml">
        <link rel="alternate" type="text/html" href="/about">
        <link rel="stylesheet" type="application/rss+xml" href="/no">
        <link rel="alternate" type="application/rss+xml" href="">
        <link rel="alternate" type="application/rss+xml" href="/k" class="comments">
        <link rel="alternate" type="application/x-rss+xml" href="/x">
        <link rel="alternate" type="TEXT/RDF" href="/y">
        <link rel="alternate" type="application/atom" href="/z">
        <link rel="alternate" type="application/json" href="/data.json">
        <link rel="alternate" type="text/plain" href="/w">
        <link rel="alternate" type="text/html" href="/my-rss">
        <link rel="alternate" href="/untyped.xml">
        <link rel="alternate" type="text/html" href="/my-atom">
        <link rel="alternate" type="text/html" href="/my-feed">
        <link rel="alternate" type="text/html" href="/My-RSS">
      HTML

      expect(described_class.loose_hrefs(doc)).to eq(%w[/j /r /index.xml /k /x /y /z /my-rss /untyped.xml
                                                        /my-atom /my-feed /My-RSS])
    end
  end

  describe '.from_document ordering' do
    it 'ranks head alternates before body ones and caps the body ones at three after the skip rule',
       :aggregate_failures do
      links = described_class.from_document(doc(<<~HTML))
        <head>
          <link rel="alternate" type="application/rss+xml" href="/h0.xml">
          <link rel="alternate" type="application/atom+xml" href="/h1.xml">
        </head>
        <body>
          <link rel="alternate" type="application/rss+xml" href="/b0.xml">
          <link rel="alternate" type="application/rss+xml" href="/comments/b.xml">
          <link rel="alternate" type="application/rss+xml" href="/b1.xml">
          <link rel="alternate" type="application/rss+xml" href="/b2.xml">
          <link rel="alternate" type="application/rss+xml" href="/b3.xml">
        </body>
      HTML

      expect(links.map(&:href)).to eq(%w[/h0.xml /h1.xml /b0.xml /b1.xml /b2.xml])
    end

    it 'does not read the host for the skip rule', :aggregate_failures do
      links = described_class.from_document(doc(<<~HTML))
        <head>
          <link rel="alternate" type="application/rss+xml" href="https://comments.example.net/feed">
          <link rel="alternate" type="application/rss+xml" href="https://example.net/comments/feed">
          <link rel="alternate" type="application/rss+xml" href="//rest.example.net/wp-json/x">
          <link rel="alternate" type="application/rss+xml" href="//example.net">
        </head>
      HTML

      expect(links.map(&:href)).to eq(%w[https://comments.example.net/feed //example.net])
    end
  end

  describe '.from_document mime types' do
    it 'names the canonical type and ignores oembed and non-alternate links', :aggregate_failures do
      links = described_class.from_document(doc(<<~HTML))
        <link rel="alternate" type="APPLICATION/ATOM+XML; charset=utf-8" href="/atom.xml">
        <link rel="alternate" type="application/json+oembed" href="/oembed.json">
        <link rel="alternate stylesheet" type="text/css" href="/theme.css">
      HTML

      expect(links.map(&:mime_type)).to eq(%w[application/atom+xml])
    end
  end

  describe '.anchor_urls' do
    let(:page) { Html2rss::Url.from_absolute('https://example.com/') }

    it 'keeps feed-shaped anchors, drops sitemaps, comments and fragments, and caps the count', :aggregate_failures do
      html = '<a href="/sitemap.xml">s</a><a href="/c/comments.rss">c</a><a href=" /a.rss#top ">a</a>' \
             '<a href="/b.atom ">b</a><a href="/c.RDF">c</a><a href="/d.xml">d</a>' \
             '<a href="/?feed=rss2">e</a><a href="/f.xml?x=1">no</a><a href="/about">no</a><a href="/g.rss">g</a>'

      expect(described_class.anchor_urls(doc(html), page).map(&:to_s)).to eq(
        %w[https://example.com/a.rss https://example.com/b.atom https://example.com/c.RDF https://example.com/d.xml https://example.com/?feed=rss2]
      )
    end

    it 'drops empty and multi-line fragments and repeated links' do
      html = '<a href="/h.rss#">h</a><a href="/m.rss#a&#10;b">m</a><a href="/h.rss">dup</a>'

      expect(described_class.anchor_urls(doc(html), page).map(&:to_s)).to eq(
        %w[https://example.com/h.rss https://example.com/m.rss]
      )
    end

    it 'drops off-origin and non-web anchors before the cap', :aggregate_failures do
      off = Array.new(5) { |i| %(<a href="https://other.example.net/#{i}.xml">x</a>) }.join
      html = "#{off}<a href=\"javascript:void(0).xml\">j</a><a href=\"/mine.xml\">m</a>"

      expect(described_class.anchor_urls(doc(html), page).map(&:to_s)).to eq(%w[https://example.com/mine.xml])
    end

    it 'lists one URL for repeated spellings of it' do
      html = '<a href="/a.rss">a</a><a href="https://example.com/a.rss">dup</a>'

      expect(described_class.anchor_urls(doc(html), page).map(&:to_s)).to eq(%w[https://example.com/a.rss])
    end

    it 'matches Blogger and Typo3 shapes' do
      html = '<a href="/feeds/posts/default">b</a><a href="/?id=2&amp;type=100">t</a><a href="/?type=1000">no</a>'

      expect(described_class.anchor_urls(doc(html), page).map(&:to_s)).to eq(
        %w[https://example.com/feeds/posts/default https://example.com/?id=2&type=100]
      )
    end
  end

  describe '.refresh_href' do
    {
      '0; url=/a' => '/a', '5;URL=/a' => '/a', "0;url='/a'" => '/a', '0, /a' => '/a',
      '0;url = /a b' => '/a b', '0;url=/a ' => '/a', '10;url=/a' => '/a', ';url=/a' => nil,
      '0' => nil, '0;url=' => nil, '' => nil
    }.each do |content, expected|
      it "reads #{content.inspect} as #{expected.inspect}" do
        expect(described_class.refresh_href(doc(%(<meta http-equiv="Refresh" content="#{content}">)))).to eq(expected)
      end
    end

    it 'reads the first valid refresh of the document', :aggregate_failures do
      html = '<meta http-equiv="content-type" content="0;url=/no"><meta http-equiv="refresh" content="abc">' \
             '<meta http-equiv="REFRESH" content="0;url=/yes"><meta http-equiv="refresh" content="0;url=/later">'

      expect(described_class.refresh_href(doc(html))).to eq('/yes')
      expect(described_class.refresh_href(doc('<meta http-equiv="refresh" content="3"><meta http-equiv="refresh" ' \
                                              'content="0;url=/later">'))).to be_nil
      expect(described_class.refresh_href(doc('<meta name="refresh" content="0;url=/no">'))).to be_nil
    end
  end
end

# rubocop:enable RSpec/ExampleLength
