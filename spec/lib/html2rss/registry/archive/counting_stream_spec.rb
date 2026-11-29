# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Registry::Archive::CountingStream do
  subject(:stream) { described_class.new(StringIO.new('abcdefghij'), limit: 6, label: 'test', seekable:) }

  let(:seekable) { true }
  let(:archive_error) { Html2rss::Registry::ArchiveError }

  describe '#read' do
    it 'returns the bytes and fills the output buffer', :aggregate_failures do
      buffer = +''

      expect(stream.read(3, buffer)).to eq('abc')
      expect(buffer).to eq('abc')
    end

    it 'allows reads up to the limit and rejects the next byte', :aggregate_failures do
      expect(stream.read(6)).to eq('abcdef')
      expect { stream.read(1) }.to raise_error(archive_error, 'Archive exceeds max test bytes (6)')
    end

    it 'returns nil at end of input without counting' do
      expect(described_class.new(StringIO.new(''), limit: 0, label: 'x').read(1)).to be_nil
    end
  end

  describe '#seek' do
    it 'counts forward skips for absolute and relative seeks', :aggregate_failures do
      expect { stream.seek(7) }.to raise_error(archive_error, /max test bytes/)
      expect { described_class.new(StringIO.new('abcdefghij'), limit: 6, label: 'test').seek(7, IO::SEEK_CUR) }
        .to raise_error(archive_error, /max test bytes/)
    end

    it 'seeks the underlying stream when seekable', :aggregate_failures do
      stream.seek(4)

      expect(stream.pos).to eq(4)
      expect(stream.read(2)).to eq('ef')
    end

    context 'when not seekable' do
      let(:seekable) { false }

      it 'discards skipped bytes by reading' do
        stream.seek(4)

        expect(stream.read(2)).to eq('ef')
      end
    end

    it 'does not count backwards seeks', :aggregate_failures do
      stream.read(4)
      stream.seek(0)
      stream.seek(0, IO::SEEK_CUR)

      expect(stream.pos).to eq(0)
      expect(stream.read(2)).to eq('ab')
    end
  end

  describe '#rewind' do
    it 'resets the count and the position', :aggregate_failures do
      stream.read(6)
      stream.rewind

      expect(stream.pos).to eq(0)
      expect(stream.read(6)).to eq('abcdef')
    end
  end

  describe '#eof? and #close' do
    it 'delegate to the wrapped stream', :aggregate_failures do
      io = StringIO.new('a')
      wrapped = described_class.new(io, limit: 5, label: 'x')

      expect(wrapped.eof?).to be(false)
      wrapped.close
      expect(io).to be_closed
    end
  end
end
