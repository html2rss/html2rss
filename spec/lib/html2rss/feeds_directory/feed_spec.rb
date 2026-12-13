# frozen_string_literal: true

RSpec.describe Html2rss::FeedsDirectory::Feed do
  let(:dir) { Dir.mktmpdir('html2rss-feed') }

  describe '.guard' do
    it 'returns the block value' do
      expect(described_class.guard(dir) { :ok }).to eq(:ok)
    end

    it 'scrubs the directory from a filesystem error', :aggregate_failures do
      expect { described_class.guard(dir) { raise Errno::EACCES, "#{dir}/a #{dir}/b" } }
        .to raise_error(Html2rss::FeedsDirectory::StorageFailed,
                        'Feeds directory unusable: Permission denied - <feeds directory>/a <feeds directory>/b')
    end
  end

  describe '.read' do
    let(:file) { File.join(dir, 'a.yml') }

    it 'reads a mapping with its mtime' do
      File.write(file, "a: 1\n")

      expect(described_class.read(file)).to eq([{ a: 1 }, File.mtime(file), nil])
    end

    it 'reports each unusable file without raising', :aggregate_failures do
      File.write(file, "a: [\n")
      expect(described_class.read(file)).to eq([{}, File.mtime(file), 'not readable YAML'])
      File.write(file, '- x')
      expect(described_class.read(file)).to eq([{}, File.mtime(file), 'not a YAML mapping'])
      expect(described_class.read(File.join(dir, 'gone.yml'))).to eq([{}, nil, nil])
    end
  end
end
