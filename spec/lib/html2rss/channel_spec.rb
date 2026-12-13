# frozen_string_literal: true

# rubocop:disable RSpec/MultipleMemoizedHelpers

require 'timecop'

RSpec.describe Html2rss::Channel do
  subject(:instance) { described_class.from_response(response, overrides:) }

  let(:overrides) { {} }
  let(:response) { build_response.call(body:, headers:, url:) }
  let(:body) { '' }
  let(:headers) { default_headers }
  let(:url) { Html2rss::Url.from_absolute('https://example.com') }
  let(:build_response) do
    lambda do |body:, headers:, url:|
      Html2rss::RequestService::Response.new(body:, headers:, url:)
    end
  end
  let(:default_headers) do
    {
      'content-type' => 'text/html',
      'cache-control' => 'max-age=120, private, must-revalidate',
      'last-modified' => 'Tue, 01 Jan 2019 00:00:00 GMT'
    }
  end
  let(:build_html_with_meta) { ->(name:, content:) { "<head><meta name=\"#{name}\" content=\"#{content}\"></head>" } }
  let(:build_html_with_property) do
    ->(property:, content:) { "<head><meta property=\"#{property}\" content=\"#{content}\"></head>" }
  end

  # Shared examples for override behavior
  shared_examples 'returns overridden value' do |method, override_key, expected_value|
    context "when overrides[:#{override_key}] is present" do
      let(:overrides) { { override_key => expected_value } }

      it { expect(instance.public_send(method)).to eq(expected_value) }
    end
  end

  shared_examples 'falls back to meta content' do |method, meta_name, expected_content|
    context "with #{meta_name} meta tag" do
      let(:body) { build_html_with_meta.call(name: meta_name, content: expected_content) }

      it { expect(instance.public_send(method)).to eq(expected_content) }
    end
  end

  describe '#title' do
    context 'with a title' do
      let(:body) { '<html><head><title>Example</title></head></html>' }

      it 'extracts the title' do
        expect(instance.title).to eq('Example')
      end
    end

    context 'with a title containing extra spaces' do
      let(:body) { '<html><head><title>  Example   Title  </title></head></html>' }

      it 'extracts and strips the title' do
        expect(instance.title).to eq('Example Title')
      end
    end

    context 'without a title' do
      let(:body) { '<html><head></head></html>' }

      it 'generates a title from the URL' do
        expect(instance.title).to eq('example.com')
      end
    end

    it_behaves_like 'returns overridden value', :title, :title, 'Custom Title'

    context 'with empty title tag' do
      let(:body) { '<html><head><title></title></head></html>' }

      it 'generates a title from the URL' do
        expect(instance.title).to eq('example.com')
      end
    end
  end

  describe '#language' do
    let(:headers) { { 'content-language' => nil, 'content-type': 'text/html' } }

    context 'with <html lang> attribute' do
      let(:body) { '<!doctype html><html lang="fr"><body></body></html>' }

      it 'extracts the language' do
        expect(instance.language).to eq('fr')
      end
    end

    context 'with a content-language header' do
      let(:headers) { { 'content-language' => 'en-US', 'content-type': 'text/html' } }

      it 'extracts the language' do
        expect(instance.language).to eq('en')
      end
    end

    { 'DE' => 'de', 'ZH-tw' => 'zh', 'En-US' => 'en' }.each do |tag, expected|
      context "with the mixed-case content-language tag #{tag}" do
        let(:headers) { { 'content-language' => tag, 'content-type': 'text/html' } }

        it 'extracts the lowercase language' do
          expect(instance.language).to eq(expected)
        end
      end
    end

    context 'with a differently cased content-language header name' do
      let(:headers) { { 'content-type': 'text/html', 'Content-Language' => 'de' } }

      it 'extracts the language' do
        expect(instance.language).to eq('de')
      end
    end

    context 'with an uppercase content-language header and a root lang' do
      let(:headers) { { 'Content-Language' => 'DE', 'content-type': 'text/html' } }
      let(:body) { '<html lang="fr"><body></body></html>' }

      it 'prefers the header' do
        expect(instance.language).to eq('de')
      end
    end

    context 'with an uppercase content-language list' do
      let(:headers) { { 'content-language' => 'DE, EN', 'content-type': 'text/html' } }

      it 'extracts the first language' do
        expect(instance.language).to eq('de')
      end
    end

    context 'with an uppercase three-letter content-language tag' do
      let(:headers) { { 'content-language' => 'JAV', 'content-type': 'text/html' } }
      let(:body) { '<html lang="fr"><body></body></html>' }

      it 'keeps it invalid and reads the root lang' do
        expect(instance.language).to eq('fr')
      end
    end

    context 'with a Kelvin-sign content-language tag' do
      let(:headers) { { 'content-language' => "\u212Ao", 'content-type': 'text/html' } }
      let(:body) { '<html></html>' }

      it 'does not fold it to ASCII' do
        expect(instance.language).to be_nil
      end
    end

    duplicate_header_cases = {
      'jav before de' => [{ 'Content-Language' => 'jav', 'content-language' => 'de' }, 'de'],
      'de before jav' => [{ 'content-language' => 'de', 'Content-Language' => 'jav' }, 'de'],
      'cased pair, no exact key' => [{ 'Content-Language' => 'jav', 'CONTENT-LANGUAGE' => 'de' }, nil]
    }

    duplicate_header_cases.each do |name, (extra, expected)|
      context "with duplicate content-language headers (#{name})" do
        let(:headers) { extra.merge('content-type': 'text/html') }
        let(:body) { '<html></html>' }

        it 'uses the exact-name header first, else the first match' do
          expect(instance.language).to eq(expected)
        end
      end
    end

    context 'with a content-language list' do
      let(:headers) { { 'content-language' => 'de, en', 'content-type': 'text/html' } }

      it 'extracts the first language' do
        expect(instance.language).to eq('de')
      end
    end

    context 'with a three-letter content-language tag' do
      let(:headers) { { 'content-language' => 'jav', 'content-type': 'text/html' } }
      let(:body) { '<html lang="fr"><body></body></html>' }

      it 'does not reduce it to a two-letter tag and reads the root lang instead' do
        expect(instance.language).to eq('fr')
      end
    end

    %w[jav fry].each do |tag|
      context "with the content-language tag #{tag} and no root lang" do
        let(:headers) { { 'content-language' => tag, 'content-type': 'text/html' } }
        let(:body) { '<html></html>' }

        it 'extracts nil' do
          expect(instance.language).to be_nil
        end
      end
    end

    context 'without a language' do
      let(:body) { '<html></html>' }

      it 'extracts nil' do
        expect(instance.language).to be_nil
      end
    end

    it_behaves_like 'returns overridden value', :language, :language, 'es'

    context 'with a root lang and a different nested lang' do
      let(:body) { '<html lang="de-AT"><body><blockquote lang="fr">Bonjour</blockquote></body></html>' }

      it 'keeps the root value as written' do
        expect(instance.language).to eq('de-AT')
      end
    end

    context 'without a root lang but with a nested lang' do
      let(:body) { '<html><body><blockquote lang="fr">Bonjour</blockquote></body></html>' }

      it 'extracts nil' do
        expect(instance.language).to be_nil
      end
    end

    context 'with a blank root lang' do
      let(:body) { '<html lang="  "><body><div lang="fr">Bonjour</div></body></html>' }

      it 'extracts nil' do
        expect(instance.language).to be_nil
      end
    end

    context 'when resolved on its own, as the heuristics scope by it' do
      let(:body) { '<html lang="de-AT"><body></body></html>' }
      let(:headers) { { 'content-language' => nil, 'content-type': 'text/html' } }

      it 'reads the root lang as written, with no overrides', :aggregate_failures do
        expect(described_class.language_for(response)).to eq('de-AT')
        expect(described_class.language_for(response, {})).to eq('de-AT')
        expect(described_class.language_for(response)).to eq(described_class.from_response(response).language)
      end

      it 'lets an override win, and ignores a nil one', :aggregate_failures do
        expect(described_class.language_for(response, { language: 'sv' })).to eq('sv')
        expect(described_class.language_for(response, { language: nil })).to eq('de-AT')
      end

      it 'reduces a content-language header to a String of two letters', :aggregate_failures do
        headers = { 'content-language' => 'en-US', 'content-type': 'text/html' }
        with_header = build_response.call(body:, headers:, url:)

        expect(described_class.language_for(with_header)).to eq('en').and be_a(String)
      end
    end

    context 'with a content-language header and a different root lang' do
      let(:headers) { { 'content-language' => 'en-US', 'content-type': 'text/html' } }
      let(:body) { '<html lang="fr"><body></body></html>' }

      it 'prefers the header' do
        expect(instance.language).to eq('en')
      end
    end
  end

  describe '#description' do
    context 'with html_response having a description' do
      let(:body) do
        '<head><meta name="description" content="Example"></head>'
      end

      it 'extracts the description' do
        expect(instance.description).to eq('Example')
      end
    end

    context 'with html_response without having a description' do
      let(:body) { '<head></head>' }

      it 'generates a default description' do
        expect(instance.description).to eq 'Latest items from https://example.com/'
      end
    end

    context 'when overrides[:description] is present and not empty' do
      let(:overrides) { { description: 'Overridden Description' } }

      it 'returns the overridden description' do
        expect(instance.description).to eq('Overridden Description')
      end
    end

    it_behaves_like 'falls back to meta content', :description, 'description', 'Example'

    context 'when overrides[:description] is empty' do
      let(:overrides) { { description: '' } }
      let(:body) { build_html_with_meta.call(name: 'description', content: 'Example') }

      it 'falls back to meta description' do
        expect(instance.description).to eq('Example')
      end
    end
  end

  describe '#image' do
    context 'with a og:image' do
      let(:body) do
        '<head><meta property="og:image" content="https://example.com/images/rock.jpg" />
</head>'
      end

      it 'extracts the url' do
        expect(instance.image.to_s).to eq('https://example.com/images/rock.jpg')
      end
    end

    context 'without a og:image' do
      let(:body) { '<head></head>' }

      it 'extracts nil' do
        expect(instance.image).to be_nil
      end
    end

    it_behaves_like 'returns overridden value', :image, :image,
                    Html2rss::Url.from_absolute('https://example.com/override.jpg')

    context 'with og:image meta tag' do
      let(:body) { build_html_with_property.call(property: 'og:image', content: 'https://example.com/image.jpg') }

      it 'extracts the image URL' do
        expect(instance.image.to_s).to eq('https://example.com/image.jpg')
      end
    end

    context 'with a relative og:image' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com/blog/post') }
      let(:body) { build_html_with_property.call(property: 'og:image', content: '/img/cover.jpg') }

      it 'resolves it against the page URL' do
        expect(instance.image.to_s).to eq('https://example.com/img/cover.jpg')
      end
    end

    context 'with a path-relative og:image and a <base href>' do
      let(:url) { Html2rss::Url.from_absolute('https://example.com/blog/post') }
      let(:body) do
        '<head><base href="https://cdn.example.org/assets/">' \
          '<meta property="og:image" content="img/cover.jpg"></head>'
      end

      it 'resolves it against the base URL' do
        expect(instance.image.to_s).to eq('https://cdn.example.org/assets/img/cover.jpg')
      end
    end

    context 'with a protocol-relative og:image' do
      let(:url) { Html2rss::Url.from_absolute('http://example.com/') }
      let(:body) { build_html_with_property.call(property: 'og:image', content: '//cdn.example.com/x.jpg') }

      it 'takes the page scheme' do
        expect(instance.image.to_s).to eq('http://cdn.example.com/x.jpg')
      end
    end

    context 'with a data: og:image' do
      let(:body) { build_html_with_property.call(property: 'og:image', content: 'data:image/png;base64,AAAA') }

      it { expect(instance.image).to be_nil }
    end

    context 'with a javascript: og:image' do
      let(:body) { build_html_with_property.call(property: 'og:image', content: 'javascript:alert(1)') }

      it { expect(instance.image).to be_nil }
    end

    context 'with a relative og:image and an image override' do
      let(:overrides) { { image: Html2rss::Url.from_absolute('https://example.com/override.jpg') } }
      let(:body) { build_html_with_property.call(property: 'og:image', content: '/img/cover.jpg') }

      it 'keeps the override' do
        expect(instance.image.to_s).to eq('https://example.com/override.jpg')
      end
    end

    context 'with a relative og:image and a nil image override' do
      let(:overrides) { { image: nil } }
      let(:body) { build_html_with_property.call(property: 'og:image', content: '/img/cover.jpg') }

      it 'falls back to the resolved og:image' do
        expect(instance.image.to_s).to eq('https://example.com/img/cover.jpg')
      end
    end

    context 'without html_response' do
      let(:body) { '' }
      let(:headers) { { 'content-type' => 'application/json' } }

      it 'returns nil' do
        expect(instance.image).to be_nil
      end
    end
  end

  describe '#last_build_date' do
    context 'with a last-modified header' do
      it 'parses the header into a Time' do
        expect(instance.last_build_date).to eq(Time.httpdate('Tue, 01 Jan 2019 00:00:00 GMT'))
      end
    end

    context 'without a last-modified header' do
      let(:headers) do
        {
          'content-type' => 'text/html',
          'cache-control' => 'max-age=120, private, must-revalidate'
        }
      end

      it 'defaults to Time.now' do
        Timecop.freeze(Time.now) do
          expect(instance.last_build_date).to eq Time.now
        end
      end
    end
  end

  describe 'last_build_date normalization' do
    let(:built) do
      lambda do |last_build_date|
        described_class.new(
          title: 't', url: 'https://example.com', description: 'd', language: 'en', ttl: 60,
          last_build_date:, image: nil, author: nil
        )
      end
    end

    # rubocop:disable-next RSpec/ExampleLength -- Time, HTTP-date, subclasses, and rejection
    it 'accepts a Time or HTTP-date and rejects anything else', :aggregate_failures do
      stamp = Class.new(Time).allocate
      http_date = 'Tue, 01 Jan 2019 00:00:00 GMT'
      string_subclass = Class.new(String).new(http_date)

      expect(built.call(stamp).last_build_date).to equal(stamp)
      expect(built.call(http_date).last_build_date).to eq(Time.httpdate(http_date))
      expect(built.call(string_subclass).last_build_date).to eq(Time.httpdate(http_date))
      expect do
        built.call(1)
      end.to raise_error(Html2rss::InvalidOption, 'last_build_date must be a Time or HTTP-date String')
    end
  end

  describe '#ttl' do
    context 'with a cache-control header' do
      it 'extracts the ttl' do
        expect(instance.ttl).to eq(2)
      end
    end

    context 'without a cache-control header' do
      let(:headers) { { 'content-type' => 'text/html' } }

      it 'defaults to 360 minutes' do
        expect(instance.ttl).to eq(360)
      end
    end

    it_behaves_like 'returns overridden value', :ttl, :ttl, 60
  end

  describe '#author' do
    it_behaves_like 'falls back to meta content', :author, 'author', 'John Doe'
    it_behaves_like 'returns overridden value', :author, :author, 'Jane Doe'

    context 'without html_response' do
      let(:body) { '' }
      let(:headers) { { 'content-type' => 'application/json' } }

      it 'returns nil' do
        expect(instance.author).to be_nil
      end
    end

    context 'with a followed native feed' do
      let(:body) { build_html_with_meta.call(name: 'author', content: 'Hosting Platform Inc') }
      let(:feed) { Html2rss::Syndication::ChannelFacts.new(author: 'Show Host') }
      let(:with_feed) { ->(overrides) { described_class.from_response(response, overrides:, feed:).author } }

      it 'prefers the config author, then the feed author, then the page meta author', :aggregate_failures do
        expect(with_feed.call({ author: 'Config Author' })).to eq('Config Author')
        expect(with_feed.call({})).to eq('Show Host')
        expect(described_class.from_response(response, feed: Html2rss::Syndication::ChannelFacts.new).author)
          .to eq('Hosting Platform Inc')
      end
    end
  end

  describe '#categories and #explicit' do
    it 'are unstated without a followed native feed', :aggregate_failures do
      expect(instance.categories).to eq([])
      expect(instance.explicit).to be_nil
    end

    it 'carry what the followed native feed states', :aggregate_failures do
      feed = Html2rss::Syndication::ChannelFacts.new(categories: [%w[Arts Books]], explicit: false)
      channel = described_class.from_response(response, feed:)

      expect(channel.categories).to eq([%w[Arts Books]])
      expect(channel.explicit).to be(false)
    end
  end

  describe 'immutability' do
    # rubocop:disable-next RSpec/ExampleLength -- freeze + Url normalize + caller isolation
    it 'freezes retained strings and resists caller mutation of override image input', :aggregate_failures do
      image = +'https://example.com/override.jpg'
      channel = described_class.from_response(response, overrides: { title: +'Mutable', image: })

      expect(channel.title).to be_frozen
      expect(channel.categories).to be_frozen
      expect(channel.with(categories: [[+'Arts']]).categories.first.first).to be_frozen
      expect(channel.image).to be_a(Html2rss::Url)
      expect(channel.last_build_date).to be_a(Time)
      expect { channel.title << 'X' }.to raise_error(FrozenError)

      image.replace('https://evil.example/x.jpg')
      expect(channel.image.to_s).to eq('https://example.com/override.jpg')
    end

    # rubocop:disable-next RSpec/ExampleLength -- Marshal round-trip freeze contract
    it 're-freezes nested state after Marshal.round-trip', :aggregate_failures do
      feed = Html2rss::Syndication::ChannelFacts.new(categories: [%w[Arts Books]], explicit: true)
      channel = described_class.from_response(response, overrides: { title: 'Cached' }, feed:)
      restored = Marshal.load(Marshal.dump(channel))

      expect(restored).to eq(channel)
      expect(restored).to be_frozen
      expect(restored.title).to be_frozen
      expect(restored.categories.first).to be_frozen
      expect(restored.last_build_date).to be_a(Time)
      expect { restored.title << 'X' }.to raise_error(FrozenError)
    end
  end
end
# rubocop:enable RSpec/MultipleMemoizedHelpers
