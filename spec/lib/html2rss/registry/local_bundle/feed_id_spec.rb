# frozen_string_literal: true

RSpec.describe Html2rss::Registry::LocalBundle::FeedId do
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
  end

  describe '.usable?' do
    it 'accepts registry ids and rejects empty or dot-only segments', :aggregate_failures do
      expect(%w[a a/b a.b-c_d].map { described_class.usable?(_1) }).to all(be(true))
      expect(['', 'A', 'a//b', '/a', 'a/', '.', 'a/../b', 'a b'].map { described_class.usable?(_1) }).to all(be(false))
    end
  end
end
