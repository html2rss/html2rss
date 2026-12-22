# frozen_string_literal: true

# rubocop:disable RSpec/MultipleMemoizedHelpers

require 'support/linear_work'

RSpec.describe Html2rss::AutoSource::Scraper::WordpressApi do
  subject(:instance) { described_class.new(parsed_body, url:, request_session:) }

  let(:parsed_body) { Nokogiri::HTML5(index_html) }
  let(:posts_json) { File.read(File.join(fixture_root, 'posts.json')) }
  let(:index_html) { File.read(File.join(fixture_root, 'index.html')) }
  let(:fixture_root) { File.expand_path('../../../../fixtures/auto_source/wordpress_api', __dir__) }
  let(:request_session) { instance_double(Html2rss::RequestSession) }
  let(:url) { Html2rss::Url.from_absolute('https://example.com/blog') }

  it 'keeps every regexp constant linear-time' do
    expect { LinearWork.assert_linear_regexps(described_class) }.not_to raise_error
  end

  describe '.articles?' do
    it 'returns true when the page exposes the WordPress API link' do
      expect(described_class.articles?(parsed_body)).to be(true)
    end

    it 'returns false when the page does not expose the WordPress API link' do
      html = Nokogiri::HTML5('<html><head></head><body></body></html>')

      expect(described_class.articles?(html)).to be(false)
    end

    it 'returns false without a parsed document' do
      expect(described_class.articles?(nil)).to be(false)
    end
  end

  describe '.options_key' do
    it 'returns the scraper config key' do
      expect(described_class.options_key).to eq(:wordpress_api)
    end
  end

  describe '.request_slots' do
    it 'needs exactly one follow-up request when called without options' do
      expect(described_class.request_slots).to eq(1)
    end
  end

  describe '#extractable?' do
    it 'is true when the page advertises the API link' do
      expect(instance.extractable?).to be(true)
    end

    it 'is false when the page does not advertise the API link' do
      html = Nokogiri::HTML5('<html><head></head><body></body></html>')

      expect(described_class.new(html, url:, request_session:).extractable?).to be(false)
    end
  end

  describe '#initialize' do
    it 'treats the request session as optional' do
      expect(described_class.new(parsed_body, url:).each.to_a).to eq([])
    end
  end

  describe '#each (WordPress post payloads)' do
    subject(:articles) { described_class.new(parsed_body, url:, request_session:).each.to_a }

    let(:parsed_body) do
      Nokogiri::HTML5('<html><head><link rel="https://api.w.org/" href="https://example.com/wp-json/" /></head></html>')
    end
    let(:posts) { [post] }
    let(:post) do
      {
        'id' => 1,
        'link' => 'https://example.com/hello/',
        'title' => { 'rendered' => 'Hello' },
        'content' => { 'rendered' => '<p>Body</p>' },
        'excerpt' => { 'rendered' => '' },
        'date' => '2024-01-02T03:04:05',
        'categories' => []
      }
    end
    let(:response_body) { posts.to_json }
    let(:content_type) { 'application/json' }
    let(:api_response) do
      Html2rss::RequestService::Response.new(
        body: response_body,
        url: Html2rss::Url.from_absolute('https://example.com/wp-json/wp/v2/posts'),
        headers: { 'content-type' => content_type }
      )
    end

    before do
      allow(request_session).to receive(:follow_up).and_return(api_response)
      allow(Html2rss::Log).to receive(:warn)
    end

    context 'when the response contains non-post entries' do
      let(:posts) { [post, 'junk', 42] }

      it 'yields only post hashes' do
        expect(articles.map { _1.fetch(:id) }).to eq(['/hello/'])
      end
    end

    context 'when a post has String title, content and excerpt fields' do
      let(:malformed) { post.merge('title' => 'Plain', 'content' => '<p>Raw</p>', 'excerpt' => 'Lead') }
      let(:posts) { [malformed, post] }

      it 'keeps the malformed post without those fields and extracts the well-formed post', :aggregate_failures do
        expect(articles.map { _1.fetch(:id) }).to eq(['/hello/', '/hello/'])
        expect(articles.first).not_to include(:title, :description)
        expect(articles.last).to include(title: 'Hello', description: '<p>Body</p>')
      end
    end

    context 'when a post has an empty or unparseable link' do
      let(:posts) { [post.merge('link' => ''), post.merge('link' => 'https://bad host/'), post] }

      it 'skips those posts', :aggregate_failures do
        expect(articles.size).to eq(1)
        expect(articles.first.fetch(:url)).to eq(Html2rss::Url.from_absolute('https://example.com/hello/'))
      end
    end

    context 'when a post has only a link' do
      let(:post) { { 'link' => 'https://example.com/hello/' } }

      it 'omits absent attributes and defaults categories' do
        expect(articles).to eq(
          [{ id: '/hello/', url: Html2rss::Url.from_absolute('https://example.com/hello/'), categories: [] }]
        )
      end
    end

    context 'when the post carries date_gmt' do
      let(:post) { super().merge('date' => '2024-01-02T04:04:05', 'date_gmt' => '2024-01-02T03:04:05') }

      it 'marks date_gmt as UTC' do
        expect(articles.first).to include(published_at: '2024-01-02T03:04:05Z')
      end
    end

    context 'when date_gmt is the unset zero date' do
      let(:post) { super().merge('date' => '2024-01-02T04:04:05', 'date_gmt' => '0000-00-00T00:00:00') }

      it 'falls back to the site-local date' do
        expect(articles.first).to include(published_at: '2024-01-02T04:04:05')
      end
    end

    context 'when date_gmt is blank' do
      let(:post) { super().merge('date' => '2024-01-02T04:04:05', 'date_gmt' => '  ') }

      it 'falls back to the site-local date' do
        expect(articles.first).to include(published_at: '2024-01-02T04:04:05')
      end
    end

    context 'when optional fields are blank' do
      let(:post) do
        {
          'link' => 'https://example.com/hello/',
          'title' => { 'rendered' => '<p> </p>' },
          'content' => { 'rendered' => '   ' },
          'excerpt' => { 'rendered' => '  <p>Lead</p>  ' },
          'date' => '   ',
          'categories' => [3, '', 'news']
        }
      end

      it 'drops blank values and falls back to the excerpt', :aggregate_failures do
        expect(articles.first).not_to have_key(:title)
        expect(articles.first).not_to have_key(:published_at)
        expect(articles.first).to include(description: '<p>Lead</p>', categories: %w[3 news])
      end
    end

    context 'when the title holds markup' do
      let(:post) { { 'link' => 'https://example.com/hello/', 'title' => { 'rendered' => '<b>Hi</b> &amp; <i>bye</i>' } } }

      it 'strips tags and unescapes entities' do
        expect(articles.first).to include(title: 'Hi & bye')
      end
    end

    context 'when the title is a long run of unterminated tag openers' do
      let(:post) { { 'link' => 'https://example.com/hello/', 'title' => { 'rendered' => "#{'<' * 50_000}x" } } }

      it 'keeps the text' do
        expect(articles.first[:title]).to end_with('x')
      end

      it 'strips them in linear time' do # rubocop:disable RSpec/ExampleLength
        growth = LinearWork.growth(12_500, 50_000) do |count|
          allow(request_session).to receive(:follow_up).and_return(
            Html2rss::RequestService::Response.new(
              body: [post.merge('title' => { 'rendered' => "#{'<' * count}x" })].to_json, url: api_response.url,
              headers: { 'content-type' => content_type }
            )
          )
          -> { described_class.new(parsed_body, url:, request_session:).each.to_a }
        end

        expect(growth).to be < 2
      end
    end

    context 'when the link is relative to the source URL' do
      let(:url) { 'https://example.com/blog' }
      let(:post) { { 'link' => '/hello/' } }

      it 'resolves the article URL against the source URL' do
        expect(articles.first.fetch(:url)).to eq(Html2rss::Url.from_absolute('https://example.com/hello/'))
      end
    end

    context 'when the permalink is a site-root query URL' do
      let(:post) { { 'link' => 'https://example.com/?p=12' } }

      it 'uses the query as the article id' do
        expect(articles.first.fetch(:id)).to eq('/?p=12')
      end
    end

    context 'when the permalink has a path and a query' do
      let(:post) { { 'link' => 'https://example.com/hello/?x=1' } }

      it 'uses the path as the article id' do
        expect(articles.first.fetch(:id)).to eq('/hello/')
      end
    end

    context 'when the posts JSON cannot be parsed' do
      let(:url) { 'https://example.com/blog' }
      let(:response_body) { 'not json' }
      let(:fragments) do
        ['"event_name":"wordpress_api.parse_failed"', '"host":"example.com"', '"error_class":"Html2rss::RequestService::MalformedResponse"',
         'Html2rss::AutoSource::Scraper::WordpressApi: failed to parse WordPress API posts JSON (']
      end

      it 'logs a structured parse failure and yields nothing', :aggregate_failures do
        expect(articles).to eq([])
        expect(Html2rss::Log).to have_received(:warn).with(a_string_including(*fragments))
      end
    end

    context 'when the posts response is not JSON' do
      let(:content_type) { 'text/plain' }
      let(:response_body) { 'not-json' }
      let(:fragments) do
        ['"event_name":"wordpress_api.unsupported_content_type"', '"host":"example.com"',
         '"error_class":"Html2rss::RequestService::UnsupportedResponseContentType"']
      end

      it 'logs a structured unsupported-content-type warning', :aggregate_failures do
        expect(articles).to eq([])
        expect(Html2rss::Log).to have_received(:warn).with(a_string_including(*fragments))
      end
    end

    context 'when the posts request raises a library error' do
      let(:fragments) { ['"event_name":"wordpress_api.fetch_failed"', '"error_class":"Html2rss::Error"', '(Html2rss::Error: boom)'] }

      before { allow(request_session).to receive(:follow_up).and_raise(Html2rss::Error, 'boom') }

      it 'logs a structured fetch failure', :aggregate_failures do
        expect(articles).to eq([])
        expect(Html2rss::Log).to have_received(:warn).with(a_string_including(*fragments))
      end
    end

    context 'when the posts request raises a contract error' do
      before { allow(request_session).to receive(:follow_up).and_raise(Html2rss::RequestService::Context::InvalidError) }

      it 'propagates instead of logging a fetch failure' do
        expect { articles }.to raise_error(Html2rss::ContractError)
      end
    end
  end

  describe '#each' do
    subject(:articles) { instance.each.to_a }

    let(:api_response) do
      Html2rss::RequestService::Response.new(
        body: posts_json,
        url: Html2rss::Url.from_absolute(
          'https://example.com/wp-json/wp/v2/posts?_fields=id%2Ctitle%2Cexcerpt%2Ccontent%2Clink%2Cdate%2Cdate_gmt%2Ccategories&per_page=100'
        ),
        headers: { 'content-type' => 'application/json' }
      )
    end

    before do
      allow(request_session).to receive(:follow_up).and_return(api_response)
    end

    it 'requests the posts endpoint' do # rubocop:disable RSpec/ExampleLength
      articles

      expect(request_session).to have_received(:follow_up).with(
        url: api_response.url,
        relation: :auto_source,
        origin_url: url
      )
    end

    it 'normalises API posts into article hashes' do # rubocop:disable RSpec/ExampleLength
      expect(articles).to contain_exactly(
        match(
          id: '/2024/04/wordpress-api-post/',
          title: 'WordPress API post',
          description: '<p>Full content from the API.</p>',
          url: Html2rss::Url.from_absolute('https://example.com/2024/04/wordpress-api-post/'),
          published_at: '2024-04-01T12:00:00',
          categories: match_array(%w[7 9])
        ),
        match(
          id: '/2024/04/excerpt-only-post/',
          title: 'Excerpt only post',
          description: '<p>Excerpt fallback content.</p>',
          url: Html2rss::Url.from_absolute('https://example.com/2024/04/excerpt-only-post/'),
          published_at: '2024-04-02T08:15:00',
          categories: be_empty
        )
      )
    end

    it 'preserves the expected article shape for each mapped post' do
      expect(articles).to all(include(:id, :title, :description, :url, :published_at, :categories))
    end

    it 'uses the canonical article path as the article id' do
      expect(articles.map { _1[:id] }).to eq(['/2024/04/wordpress-api-post/', '/2024/04/excerpt-only-post/'])
    end

    it 'strips nested tags and HTML entities from rendered titles', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      posts_with_markup = <<~JSON
        [
          {
            "id": 99,
            "title": { "rendered": "<strong>Tom &amp; Jerry</strong> — <em>Nested</em>" },
            "content": { "rendered": "<p>Body</p>" },
            "excerpt": { "rendered": "<p>Excerpt</p>" },
            "link": "https://example.com/2024/04/tom-jerry/",
            "date": "2024-04-03T12:00:00",
            "categories": []
          }
        ]
      JSON
      allow(request_session).to receive(:follow_up).and_return(
        Html2rss::RequestService::Response.new(
          body: posts_with_markup,
          url: Html2rss::Url.from_absolute(
            'https://example.com/wp-json/wp/v2/posts?_fields=id%2Ctitle%2Cexcerpt%2Ccontent%2Clink%2Cdate%2Cdate_gmt%2Ccategories&per_page=100'
          ),
          headers: { 'content-type' => 'application/json' }
        )
      )

      article = described_class.new(parsed_body, url:, request_session:).each.first

      expect(article[:title]).to eq('Tom & Jerry — Nested')
      expect(article[:description]).to eq('<p>Body</p>')
    end

    context 'when the request session is unavailable' do
      let(:request_session) { nil }

      it 'returns no articles' do
        expect(articles).to eq([])
      end
    end

    context 'when the WordPress API returns query-style permalinks' do
      let(:posts_json) do
        <<~JSON
          [
            {
              "id": 123,
              "title": { "rendered": "First query permalink post" },
              "content": { "rendered": "<p>First body</p>" },
              "excerpt": { "rendered": "<p>First excerpt</p>" },
              "link": "https://example.com/?p=123",
              "date": "2024-04-01T12:00:00",
              "categories": []
            },
            {
              "id": 456,
              "title": { "rendered": "Second query permalink post" },
              "content": { "rendered": "<p>Second body</p>" },
              "excerpt": { "rendered": "<p>Second excerpt</p>" },
              "link": "https://example.com/?p=456",
              "date": "2024-04-02T12:00:00",
              "categories": []
            }
          ]
        JSON
      end

      it 'keeps distinct ids for query-based permalinks' do
        expect(articles.map { _1[:id] }).to eq(['/?p=123', '/?p=456'])
      end
    end

    context 'when the source URL is a paginated archive' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com/2024/04/page/2/') }
      let(:expected_follow_up) { { url: api_response.url, relation: :auto_source, origin_url: url } }
      let(:api_response) do
        Html2rss::RequestService::Response.new(
          body: posts_json,
          url: Html2rss::Url.from_absolute(
            'https://example.com/wp-json/wp/v2/posts?' \
            '_fields=id%2Ctitle%2Cexcerpt%2Ccontent%2Clink%2Cdate%2Cdate_gmt%2Ccategories&' \
            'after=2024-04-01T00%3A00%3A00Z&before=2024-05-01T00%3A00%3A00Z&page=2&per_page=100'
          ),
          headers: { 'content-type' => 'application/json' }
        )
      end

      it 'requests the posts endpoint with archive page context' do
        articles

        expect(request_session).to have_received(:follow_up).with(expected_follow_up)
      end
    end
  end
end

# rubocop:enable RSpec/MultipleMemoizedHelpers
