# frozen_string_literal: true

# Pins the uri-whatwg_parser behavior +Html2rss::Url.parse+ builds on (see the comment there). A failure means the
# gem changed: re-check the shim, and remove it when the two gap examples start failing.
RSpec.describe 'uri-whatwg_parser contract' do
  let(:parser) { URI::WHATWG_PARSER }

  describe 'URI::WhatwgParser#split' do
    it 'returns the nine URI components, with the default port kept and dot segments resolved' do
      expect(parser.split('https://u:p@Example.com:8080/a/../b?q#f'))
        .to eq(['https', 'u:p', 'example.com', 8080, nil, '/b', nil, 'q', 'f'])
    end

    it 'returns an opaque part for a URL without a hierarchical path' do
      expect(parser.split('mailto:a@b?x=1')).to eq(['mailto', nil, nil, nil, nil, nil, 'a@b', 'x=1', nil])
    end

    it 'resolves a relative reference against a base, and leaves a relative one without a base to stdlib' do
      expect([parser.split('x', base: 'https://e.com/d/')[5], parser.split('/a?b')[5, 3]])
        .to eq(['/d/x', ['/a', nil, 'b']])
    end
  end

  describe 'URI::WhatwgParser#path' do
    it 'exposes the segments of the last split, which set_raw_path needs for the "/." prefix' do
      parser.split('non-spec:/.//p')

      expect(parser.path).to eq(['', 'p'])
    end
  end

  describe 'upstream gaps Html2rss::Url.parse works around' do
    it 'still builds URI::MailTo from #parse, which rejects a valid opaque mailto URL' do
      expect { parser.parse('mailto:addr1?to=jon') }.to raise_error(URI::Error)
    end

    it 'still drops a non-special scheme port that stdlib knows as a default from #parse' do
      expect(parser.parse('ldap://h:389/x').to_s).to eq('ldap://h/x')
    end
  end
end
