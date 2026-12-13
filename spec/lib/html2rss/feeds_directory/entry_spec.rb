# frozen_string_literal: true

RSpec.describe Html2rss::FeedsDirectory::Entry do
  describe '#path' do
    it 'is the config path relative to the feeds directory' do
      entry = described_class.new(id: 'a/b', url: nil, title: nil, saved_at: nil, digest: 'd')

      expect(entry.path).to eq('configs/a/b.yml')
    end
  end

  describe '#to_h' do
    it 'is the wire shape with an ISO 8601 UTC saved_at' do
      entry = described_class.new(id: 'a', url: 'https://example.com', title: 'T',
                                  saved_at: Time.new(2026, 1, 2, 4, 4, 5, '+01:00'), digest: 'd')

      expect(entry.to_h).to eq(id: 'a', url: 'https://example.com', title: 'T', saved_at: '2026-01-02T03:04:05Z',
                               digest: 'd')
    end

    it 'carries invalid in the wire shape of an unreadable feed' do
      entry = described_class.new(id: 'a', url: nil, title: nil, saved_at: nil, digest: 'd', invalid: 'why')

      expect(entry.to_h).to include(invalid: 'why')
    end

    it 'omits invalid from the wire shape of a usable feed' do
      expect(described_class.new(id: 'a', url: nil, title: nil, saved_at: nil,
                                 digest: 'd').to_h).not_to have_key(:invalid)
    end

    it 'leaves saved_at nil for a listed file that is gone' do
      entry = described_class.new(id: 'a', url: nil, title: nil, saved_at: nil, digest: 'd')

      expect(entry.to_h).to include(saved_at: nil)
    end
  end

  describe '.read' do
    let(:file) { File.join(Dir.mktmpdir, 'a.yml') }

    def read_entry(yaml) = File.write(file, yaml) && described_class.read('configs/a.yml', file, 'd')

    it 'titles by channel title, then directory title, then id', :aggregate_failures do
      expect(read_entry("channel: {url: 'https://e.com', title: C}\ndirectory: {title: D}\n"))
        .to have_attributes(id: 'a', url: 'https://e.com', title: 'C', digest: 'd', saved_at: be_a(Time))
      expect(read_entry("channel: {url: 'https://e.com'}\ndirectory: {title: D}\n").title).to eq('D')
      expect(read_entry("channel: {url: 'https://e.com'}\n").title).to eq('a')
    end

    it 'marks invalid YAML and a non-mapping with a reason that names no path', :aggregate_failures do
      expect(read_entry("a: [\n")).to have_attributes(url: nil, invalid: 'not readable YAML')
      expect(read_entry("- x\n")).to have_attributes(url: nil, invalid: 'not a YAML mapping')
    end

    it 'lists a missing file with no url, title or time' do
      FileUtils.rm_f(file)

      expect(described_class.read('configs/a.yml', file, 'd'))
        .to have_attributes(id: 'a', url: nil, title: nil, saved_at: nil, digest: 'd')
    end
  end
end
