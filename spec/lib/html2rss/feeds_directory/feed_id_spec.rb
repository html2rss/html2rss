# frozen_string_literal: true

RSpec.describe Html2rss::FeedsDirectory::FeedId do
  describe '.default' do
    {
      'https://example.com/news' => 'example.com/news',
      'https://Example.com/News/?page=2' => 'example.com/news',
      'https://example.com/' => 'example.com',
      'https://example.com/a+b/c' => 'example.com/a-b/c',
      'https://example.com/a//b+c++d/' => 'example.com/a/b-c-d',
      'https://example.com/news/-' => 'example.com/news',
      'https://example.com/aab' => 'example.com/aab',
      'https://-a.com/x/-' => 'a.com/x',
      'https://--a.com/x' => 'a.com/x',
      'not a url' => '',
      nil => ''
    }.each do |url, expected|
      it "slugs #{url.inspect} to #{expected.inspect}" do
        expect(described_class.default(url)).to eq(expected)
      end
    end

    # Feed ids are a stable surface: these are the ids v0.40.0 derived, kept although Html2rss::Url now reads the
    # same inputs differently (dot segments resolved, IDN punycoded, host-less forms given a host).
    {
      'https://example.com/a/../b' => 'example.com/a/../b',
      'https://example.com/a/./b/' => 'example.com/a/./b',
      'https://bücher.de/straße' => '',
      'https://例え.jp/パス' => '',
      'https://example.com/a b' => '',
      'https://example.com/a\\b' => '',
      '//host/path' => 'host/path',
      'mailto:a@b.c' => '',
      'http://[::1]/x' => '1-/x',
      'http:///a' => 'a',
      'https://example.com./x' => 'example.com./x',
      'https://xn--bcher-kva.de/%C3%A4' => 'xn--bcher-kva.de/-c3-a4',
      'https://user:pw@example.com/p' => 'example.com/p',
      'https://example.com/a%20b' => 'example.com/a-20b',
      'ftp://f.example/x' => 'f.examplex'
    }.each do |url, expected|
      it "keeps the earlier id #{expected.inspect} for #{url.inspect}" do
        expect(described_class.default(url)).to eq(expected)
      end
    end
  end
end
