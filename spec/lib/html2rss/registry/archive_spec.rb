# frozen_string_literal: true

require 'spec_helper'
require 'fileutils'
require 'tmpdir'

RSpec.describe Html2rss::Registry::Archive do
  include_context 'with extraction destination'

  let(:archive_error) { Html2rss::Registry::ArchiveError }
  let(:feed_path) { File.join(destination, 'configs/example.com/feed.yml') }

  describe '.pack_dir' do
    it 'keeps nested files and dotfiles, and writes into a given io', :aggregate_failures do
      io = StringIO.new
      expect(pack_source_tree(io)).to be(io)
      described_class.extract!(io, into: destination)

      expect(extracted_files(destination)).to contain_exactly('configs/a/.hidden.yml', 'configs/a/b.yml')
      expect(File.read(File.join(destination, 'configs/a/b.yml'))).to eq('visible')
    end

    it 'packs a directory tree into a gzip tar stream' do
      described_class.extract!(pack_fixture_tar_gz, into: destination)

      expect(File.read(feed_path)).to include('example.com')
    end
  end

  describe '.extract!' do
    it 'returns the destination and creates it when missing', :aggregate_failures do
      nested = File.join(destination, 'nested/out')

      expect(described_class.extract!(pack_fixture_tar_gz, into: nested)).to eq(nested)
      expect(File.file?(File.join(nested, 'configs/example.com/feed.yml'))).to be(true)
    end

    it 'extracts an uncompressed tar stream' do
      raw = StringIO.new(Zlib::GzipReader.new(pack_fixture_tar_gz).read)
      described_class.extract!(raw, into: destination)

      expect(File.read(feed_path)).to include('example.com')
    end

    it 'rejects more entries than MAX_FILES' do
      stub_const('Html2rss::Registry::Archive::MAX_FILES', 1)

      expect { described_class.extract!(tar_gz_with_files('configs/a', 'configs/b'), into: destination) }
        .to raise_error(archive_error, 'Archive exceeds max files (1)')
    end

    it 'rejects files above MAX_FILE_BYTES' do
      stub_const('Html2rss::Registry::Archive::MAX_FILE_BYTES', 0)

      expect { described_class.extract!(pack_fixture_tar_gz, into: destination) }
        .to raise_error(archive_error, 'File exceeds max bytes (0): configs/example.com/feed.yml')
    end

    it 'rejects extraction above MAX_EXTRACT_BYTES' do
      stub_const('Html2rss::Registry::Archive::MAX_EXTRACT_BYTES', 5)

      expect { described_class.extract!(pack_fixture_tar_gz, into: destination) }
        .to raise_error(archive_error, 'Archive exceeds max extract bytes (5)')
    end

    it 'rejects input above MAX_DOWNLOAD_BYTES' do
      stub_const('Html2rss::Registry::Archive::MAX_DOWNLOAD_BYTES', 10)

      expect { described_class.extract!(pack_fixture_tar_gz, into: destination) }
        .to raise_error(archive_error, 'Archive exceeds max download bytes (10)')
    end

    it 'extracts a gzip tar archive into the destination directory' do
      described_class.extract!(pack_fixture_tar_gz, into: destination)

      expect(File.read(feed_path)).to include('example.com')
    end

    it 'rejects path traversal entries (higher smoke over BundleRelativePath)' do
      archive = tar_gz_with_entry('../escape.yml', "bad\n")

      expect { described_class.extract!(archive, into: destination) }.to raise_error(archive_error, /Path traversal/)
    end

    it 'rejects symlink entries' do
      archive = tar_gz_with_symlink('configs/link', '/etc/passwd')

      expect { described_class.extract!(archive, into: destination) }
        .to raise_error(archive_error, /Symlink not allowed/)
    end

    it 'rejects hard link entries' do
      archive = tar_gz_with_header(typeflag: '1', name: 'configs/hardlink', linkname: 'target')

      expect { described_class.extract!(archive, into: destination) }
        .to raise_error(archive_error, /Hard link not allowed/)
    end

    it 'rejects fifo entries' do
      archive = tar_gz_with_header(typeflag: '6', name: 'configs/pipe')

      expect { described_class.extract!(archive, into: destination) }.to raise_error(archive_error, /FIFO not allowed/)
    end

    it 'rejects character devices' do
      archive = tar_gz_with_header(typeflag: '3', name: 'configs/tty')

      expect { described_class.extract!(archive, into: destination) }
        .to raise_error(archive_error, 'Character device not allowed: configs/tty')
    end

    it 'rejects unknown typeflags' do
      archive = tar_gz_with_header(typeflag: 'Z', name: 'configs/odd')

      expect { described_class.extract!(archive, into: destination) }
        .to raise_error(archive_error, 'Entry type "Z" not allowed: configs/odd')
    end

    it 'rejects directories that declare content before reading it' do
      archive = tar_gz_with_header(typeflag: '5', name: 'configs/big', size: 10**10)

      expect { described_class.extract!(archive, into: destination) }
        .to raise_error(archive_error, 'Directory with content not allowed: configs/big')
    end

    it 'caps decompressed bytes including skipped bodies' do
      stub_const('Html2rss::Registry::Archive::TAR_OVERHEAD_BYTES', 0)
      stub_const('Html2rss::Registry::Archive::MAX_EXTRACT_BYTES', 100)

      expect { described_class.extract!(pack_fixture_tar_gz, into: destination) }
        .to raise_error(archive_error, /max decompressed bytes/)
    end

    it 'wraps corrupt gzip, garbage input and path clashes as ArchiveError', :aggregate_failures do
      archives = [StringIO.new(pack_fixture_tar_gz.string[0, 40]), StringIO.new('not a tar archive' * 100),
                  tar_gz_with_files('configs/a', 'configs/a/b')]

      archives.each do |archive|
        expect { described_class.extract!(archive, into: destination) }.to raise_error(archive_error, /Invalid archive/)
      end
    end
  end
end
