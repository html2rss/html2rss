# frozen_string_literal: true

RSpec.describe Html2rss::AutoSource::ArticleRules::PageDate do
  describe '.candidates' do
    let(:page) { ->(head, body = '') { Nokogiri::HTML5("<html><head>#{head}</head><body>#{body}</body></html>") } }

    it 'reads published meta names by precedence, whatever their case or attribute', :aggregate_failures do
      head = '<meta name="DC.date" content="2024-01-03"><meta itemprop="datePublished" content=" 2024-01-02 ">' \
             '<meta property="og:published_time" content="2024-01-01"><meta name="viewport" content="width=1">'

      expect(described_class.candidates(page.call(head))).to eq(%w[2024-01-01 2024-01-02 2024-01-03])
    end

    it 'keeps document order for equal names and skips a meta without a name' do
      head = '<meta http-equiv="refresh" content="5"><meta name=" date " content="b"><meta name="date" content="a">'

      expect(described_class.candidates(page.call(head))).to eq(%w[b a])
    end

    it 'reads parsely-pub-date, dcterms.created and rnews:datepublished' do
      head = '<meta name="parsely-pub-date" content="a"><meta name="dcterms.created" content="b">' \
             '<meta property="rnews:datepublished" content="c">'

      expect(described_class.candidates(page.call(head))).to eq(%w[a c b])
    end

    %w[article:modified_time og:updated_time og:modified_time dateModified dcterms.modified last-modified
       lastmod modified release_date revision_date updated_time meta].each do |name|
      it "never reads the #{name} meta as published" do
        expect(described_class.candidates(page.call(%(<meta name="#{name}" content="2024-01-01">)))).to eq([])
      end
    end

    it 'reads itemprop=datePublished, time[pubdate] and .entry-date after the meta tags, deduplicated' do
      head = '<meta property="article:published_time" content="m">'
      body = '<span class="entry-date">e</span><time pubdate datetime="2024-05-05">x</time>' \
             '<span itemprop="datePublished">i</span><meta itemprop="datePublished" content="m">'

      expect(described_class.candidates(page.call(head, body))).to eq(%w[m i 2024-05-05 e])
    end

    it 'reads the text of a time whose datetime is no valid date string' do
      body = '<time pubdate datetime="garbage">July 1, 2019</time>'

      expect(described_class.candidates(page.call('', body))).to eq(['July 1, 2019'])
    end

    it 'reads the text of a time whose datetime is padded, a bare time or a year' do
      bodies = [' 2019-07-01 ', '12:00', '2019'].map { %(<time pubdate datetime="#{_1}">July 1, 2019</time>) }

      expect(bodies.map { described_class.candidates(page.call('', _1)) }).to all(eq(['July 1, 2019']))
    end

    it 'reads an invalid datetime of an ins or a del like a time\'s, and any other element\'s as written',
       :aggregate_failures do
      expect(described_class.candidates(page.call('', '<ins class="entry-date" datetime="soon">July 1, 2019</ins>')))
        .to eq(['July 1, 2019'])
      expect(described_class.candidates(page.call('', '<div class="entry-date" datetime="soon">July 1, 2019</div>')))
        .to eq(['soon'])
    end

    it 'prefers a valid datetime over the text of the time' do
      body = '<time pubdate datetime="2019-07-02T10:00:00Z">July 1, 2019</time>'

      expect(described_class.candidates(page.call('', body))).to eq(['2019-07-02T10:00:00Z'])
    end

    it 'ignores a time without pubdate and a dateModified itemprop' do
      body = '<time datetime="2024-01-01">x</time><span itemprop="dateModified">2024-01-01</span>'

      expect(described_class.candidates(page.call('', body))).to eq([])
    end
  end
end
