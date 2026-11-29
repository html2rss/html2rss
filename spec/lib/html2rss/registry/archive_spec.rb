# frozen_string_literal: true

require 'spec_helper'
require 'fileutils'
require 'tmpdir'

RSpec.describe Html2rss::Registry::Archive do
  include_context 'with extraction destination'

  let(:archive_error) { Html2rss::Registry::ArchiveError }
  let(:feed_path) { File.join(destination, 'configs/example.com/feed.yml') }

  describe '.pack_dir' do
    it 'packs a directory tree into a gzip tar stream' do
      described_class.extract!(pack_fixture_tar_gz, into: destination)

      expect(File.read(feed_path)).to include('example.com')
    end
  end

  describe '.extract!' do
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
  end
end
