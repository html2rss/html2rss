# frozen_string_literal: true

require 'tmpdir'

RSpec.describe Html2rss::Registry::LocalBundle::Swap do
  let(:root) { Dir.mktmpdir('html2rss-swap') }
  let(:dir) { File.join(root, 'bundle') }
  let(:swap) { described_class.new(dir) }
  let(:refuse_staged) { ->(orig, from, to) { from.include?('staging') ? raise(Errno::EIO) : orig.call(from, to) } }
  let(:marker) { ->(path) { File.join(path, 'marker') } }

  after { FileUtils.remove_entry(root) }

  describe '#call' do
    it 'swaps the mutated staged copy in and returns the block value', :aggregate_failures do
      expect(swap.call { |stage| File.write(marker.call(stage), 'one') && :done }).to eq(:done)
      expect(File.read(marker.call(dir))).to eq('one')
      expect(Dir.children(root)).to contain_exactly('bundle', 'bundle.lock')
    end

    it 'starts from a copy of the live directory and keeps it when the block raises', :aggregate_failures do
      swap.call { |stage| File.write(marker.call(stage), 'one') }

      expect { swap.call { |stage| File.write(marker.call(stage), 'two') && raise('boom') } }.to raise_error('boom')
      expect(File.read(marker.call(dir))).to eq('one')
      expect(Dir.children(root)).to contain_exactly('bundle', 'bundle.lock')
    end

    it 'holds an exclusive lock on the sibling lock file while the block runs' do
      probe = -> { File.open("#{dir}.lock", File::CREAT | File::RDWR) { _1.flock(File::LOCK_EX | File::LOCK_NB) } }

      expect(swap.call { probe.call }).to be(false)
    end

    it 'creates a missing parent and stages beside the directory', :aggregate_failures do
      nested = described_class.new(File.join(root, 'deep/er/bundle'))

      expect(nested.call { _1 }).to eq(File.join(root, "deep/er/bundle.staging-#{Process.pid}"))
      expect(Dir.exist?(File.join(root, 'deep/er/bundle'))).to be(true)
    end

    it 'moves the live directory aside under its own name before the swap' do
      Dir.mkdir(dir)
      allow(File).to receive(:rename).and_call_original

      swap.call { nil }

      expect(File).to have_received(:rename).with(dir, "#{dir}.old-#{Process.pid}")
    end

    context 'with several old directories left by crashes' do
      before do
        { '1' => 60, '2' => 0, '3' => 120 }.each do |n, age|
          old = File.join(root, "bundle.old-#{n}")
          FileUtils.mkdir_p(old)
          File.write(marker.call(old), n)
          File.utime(Time.now - age, Time.now - age, old)
        end
      end

      it 'restores the newest one' do
        expect(swap.call { |stage| File.read(marker.call(stage)) }).to eq('2')
      end
    end

    it 'keeps a live directory over a leftover old one' do
      Dir.mkdir(dir)
      FileUtils.mkdir_p(File.join(root, 'bundle.old-1'))
      File.write(marker.call(dir), 'live')

      expect(swap.call { |stage| File.read(marker.call(stage)) }).to eq('live')
    end

    it 'keeps file times in the staged copy' do
      Dir.mkdir(dir)
      File.write(marker.call(dir), 'x')
      File.utime(Time.at(1_000_000), Time.at(1_000_000), marker.call(dir))

      expect(swap.call { |stage| File.mtime(marker.call(stage)) }).to eq(Time.at(1_000_000))
    end

    it 'passes a failed copy through and leaves the directory alone', :aggregate_failures do
      Dir.mkdir(dir)
      allow(FileUtils).to receive(:cp_r).and_raise(Errno::EIO)

      expect { swap.call { nil } }.to raise_error(Errno::EIO)
      expect(Dir.exist?(dir)).to be(true)
    end

    it 'sweeps staging and old leftovers of a crashed run, only of this directory', :aggregate_failures do
      %w[bundle.old-1 bundle.staging-1 bundle.stagingX other.old-1].each { Dir.mkdir(File.join(root, _1)) }
      Dir.mkdir(dir)
      swap.call { nil }

      expect(Dir.children(root)).to contain_exactly('bundle', 'bundle.lock', 'bundle.stagingX', 'other.old-1')
    end

    it 'puts the old directory back when a crash left only it' do
      FileUtils.mkdir_p(File.join(root, 'bundle.old-1'))
      File.write(marker.call(File.join(root, 'bundle.old-1')), 'kept')

      expect(swap.call { |stage| File.read(marker.call(stage)) }).to eq('kept')
    end

    [Errno::EBUSY, Errno::EXDEV].each do |error|
      it "names the mount-point constraint on #{error}" do
        Dir.mkdir(dir)
        allow(File).to receive(:rename).and_raise(error)
        failure = Html2rss::Registry::LocalBundle::UnswappableDirectoryError

        expect { swap.call { nil } }.to raise_error(failure, /Cannot replace #{dir}; mount the parent/)
      end
    end

    it 'raises the original error when no live directory existed to restore' do
      allow(File).to receive(:rename).and_wrap_original(&refuse_staged)

      expect { swap.call { nil } }.to raise_error(Errno::EIO)
    end

    it 'restores the live directory when moving the staged copy in fails', :aggregate_failures do
      Dir.mkdir(dir)
      allow(File).to receive(:rename).and_wrap_original(&refuse_staged)

      expect { swap.call { nil } }.to raise_error(Errno::EIO)
      expect(Dir.exist?(dir)).to be(true)
    end
  end
end
