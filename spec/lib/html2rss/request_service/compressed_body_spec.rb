# frozen_string_literal: true

require 'spec_helper'
require 'brotli'
require 'stringio'
require 'zlib'

RSpec.describe Html2rss::RequestService::CompressedBody do
  subject(:decoded) { described_class.decode(body, headers:, limit: 1_048_576) }

  let(:html) { '<!DOCTYPE html><html><body><div>decoded stream</div></body></html>' }
  let(:headers) { {} }

  describe 'inflate limit' do
    let(:payload) { 'a' * 200_000 }

    it 'requires the caller to name the limit' do
      expect { described_class.decode(Zlib.gzip('x')) }.to raise_error(ArgumentError, /limit/)
    end

    {
      'labeled gzip' => [{ 'content-encoding' => 'gzip' }, ->(data) { Zlib.gzip(data) }],
      'labeled zlib deflate' => [{ 'content-encoding' => 'deflate' }, ->(data) { Zlib.deflate(data) }],
      'labeled raw deflate' => [{ 'content-encoding' => 'deflate' },
                                ->(data) { Zlib::Deflate.new(9, -Zlib::MAX_WBITS).deflate(data, Zlib::FINISH) }],
      'labeled brotli' => [{ 'content-encoding' => 'br' }, ->(data) { Brotli.deflate(data) }],
      'unlabeled gzip' => [{}, ->(data) { Zlib.gzip(data) }],
      'unlabeled octet-stream brotli' => [{ 'content-type' => 'application/octet-stream' }, lambda { |data|
        Brotli.deflate(data)
      }]
    }.each do |label, (stream_headers, encode)|
      it "raises ResponseTooLarge once #{label} output passes the limit" do
        expect { described_class.decode(encode.call(payload), headers: stream_headers, limit: payload.bytesize - 1) }
          .to raise_error(Html2rss::RequestService::ResponseTooLarge, /exceeded #{payload.bytesize - 1} bytes/)
      end
    end

    {
      'truncated labeled zlib deflate' => [{ 'content-encoding' => 'deflate' }, lambda { |data|
        Zlib.deflate(data)[0...-8]
      }],
      'truncated labeled brotli' => [{ 'content-encoding' => 'br' }, ->(data) { Brotli.deflate(data)[0...-4] }],
      'truncated labeled gzip' => [{ 'content-encoding' => 'gzip' }, ->(data) { Zlib.gzip(data)[0...-12] }],
      'bad-CRC labeled gzip' => [{ 'content-encoding' => 'gzip' }, ->(data) { Zlib.gzip(data)[0...-8] + ("\0" * 8) }]
    }.each do |label, (stream_headers, corrupt)|
      it "raises MalformedResponse for a #{label} body" do
        expect { described_class.decode(corrupt.call(payload), headers: stream_headers, limit: payload.bytesize) }
          .to raise_error(Html2rss::RequestService::MalformedResponse, /not valid/)
      end
    end

    it 'asks brotli for bounded output steps' do # rubocop:disable RSpec/ExampleLength -- spies on the real decompressor
      decompressor = Brotli::Decompressor.new
      allow(Brotli::Decompressor).to receive(:new).and_return(decompressor)
      allow(decompressor).to receive(:process).and_call_original

      described_class.decode(Brotli.deflate(payload), headers: { 'content-encoding' => 'br' }, limit: payload.bytesize)
      expect(decompressor).to have_received(:process)
        .with(anything, output_buffer_limit: described_class::CHUNK_BYTES).at_least(:twice)
    end

    it 'returns an empty labeled body unchanged' do
      expect(described_class.decode('', headers: { 'content-encoding' => 'gzip' }, limit: 1)).to eq('')
    end

    it 'passes a body with an encoding core cannot decode through unchanged' do
      expect(described_class.decode('plain', headers: { 'content-encoding' => 'identity' }, limit: 10)).to eq('plain')
    end

    it 'inflates a body of exactly the limit' do
      expect(described_class.decode(Zlib.gzip(payload), limit: payload.bytesize)).to eq(payload)
    end
  end

  it 'reuses Response::HTML_BODY_SNIFF instead of a lockstep copy' do
    expect(described_class::HTML_BODY_SNIFF).to equal(Html2rss::RequestService::Response::HTML_BODY_SNIFF)
  end

  context 'when the body is empty' do
    let(:body) { '' }

    it 'returns the original body' do
      expect(decoded).to eq('')
    end
  end

  context 'when body has unlabeled gzip magic bytes' do
    let(:body) do
      StringIO.new.tap { |io| Zlib::GzipWriter.wrap(io) { |gzip| gzip.write(html) } }.string
    end

    it 'inflates the unlabeled gzip body' do
      expect(decoded).to eq(html)
    end
  end

  context 'when unlabeled gzip contains bytes that are not UTF-8' do
    let(:html) { "<div>\xFF\xFE</div>".b }
    let(:body) do
      StringIO.new.tap { |io| Zlib::GzipWriter.wrap(io) { |gzip| gzip.write(html) } }.string
    end

    it 'inflates the bytes in binary encoding' do
      expect(decoded).to eq(html)
    end
  end

  context 'when decode is given a gzip body' do
    let(:gzip_body) do
      StringIO.new.tap { |io| Zlib::GzipWriter.wrap(io) { |gzip| gzip.write(html) } }.string
    end

    it 'inflates the gzip body' do
      expect(described_class.decode(gzip_body, limit: 1_048_576)).to eq(html)
    end
  end

  context 'when gzip magic is followed by a truncated payload' do
    let(:truncated) do
      gzip = StringIO.new.tap { |io| Zlib::GzipWriter.wrap(io) { |gzip| gzip.write(html) } }.string
      gzip.byteslice(0, 4)
    end

    it 'returns the original body' do
      expect(described_class.decode(truncated, limit: 1_048_576)).to eq(truncated)
    end
  end

  context 'when body has unlabeled octet-stream brotli HTML' do
    let(:headers) { { 'content-type' => 'application/octet-stream' } }
    let(:body) { Brotli.deflate(html) }

    it 'inflates the unlabeled brotli HTML body' do
      expect(decoded).to eq(html)
    end
  end

  context 'when body has mixed-case octet-stream brotli HTML' do
    let(:headers) { { 'Content-Type' => 'Application/Octet-Stream' } }
    let(:body) { Brotli.deflate(html) }

    it 'inflates the unlabeled brotli HTML body' do
      expect(decoded).to eq(html)
    end
  end

  context 'when unlabeled brotli HTML is not octet-stream' do
    let(:headers) { { 'content-type' => 'text/html' } }
    let(:body) { Brotli.deflate(html) }

    it 'leaves the body unchanged' do
      expect(decoded).to eq(body)
    end
  end

  context 'when unlabeled octet-stream brotli is not HTML' do
    let(:headers) { { 'content-type' => 'application/octet-stream' } }
    let(:body) { Brotli.deflate('plain text payload') }

    it 'leaves the body unchanged' do
      expect(decoded).to eq(body)
    end
  end

  context 'when unlabeled octet-stream brotli inflates to UTF-16 HTML' do
    let(:headers) { { 'content-type' => 'application/octet-stream' } }
    let(:body) { Brotli.deflate(html.encode(Encoding::UTF_16LE).b) }

    it 'leaves the body unchanged' do
      expect(decoded).to eq(body)
    end
  end

  context 'when unlabeled octet-stream is not brotli' do
    let(:headers) { { 'content-type' => 'application/octet-stream' } }
    let(:body) { 'PK not a brotli stream' }

    it 'leaves the body unchanged' do
      expect(decoded).to eq(body)
    end
  end

  context 'when body is nil' do
    let(:body) { nil }

    it 'returns nil' do
      expect(decoded).to be_nil
    end
  end

  context 'when body has labeled content-encoding' do
    context 'with valid gzip encoding' do
      let(:headers) { { 'content-encoding' => 'gzip' } }
      let(:body) do
        StringIO.new.tap { |io| Zlib::GzipWriter.wrap(io) { |gzip| gzip.write(html) } }.string
      end

      it 'inflates the labeled gzip body' do
        expect(decoded).to eq(html)
      end
    end

    context 'with uppercase gzip encoding and trailing spaces' do
      let(:headers) { { 'content-encoding' => ' GZIP ' } }
      let(:body) do
        StringIO.new.tap { |io| Zlib::GzipWriter.wrap(io) { |gzip| gzip.write(html) } }.string
      end

      it 'normalizes the encoding token' do
        expect(decoded).to eq(html)
      end
    end

    context 'with blank content-encoding tokens around gzip magic' do
      let(:headers) { { 'content-encoding' => ' , ' } }
      let(:body) do
        StringIO.new.tap { |io| Zlib::GzipWriter.wrap(io) { |gzip| gzip.write(html) } }.string
      end

      it 'ignores blank tokens and inflates unlabeled gzip' do
        expect(decoded).to eq(html)
      end
    end

    context 'with symbol Content-Encoding key' do
      let(:headers) { { 'Content-Encoding': 'gzip' } }
      let(:body) do
        StringIO.new.tap { |io| Zlib::GzipWriter.wrap(io) { |gzip| gzip.write(html) } }.string
      end

      it 'matches header names case-insensitively' do
        expect(decoded).to eq(html)
      end
    end

    context 'with a non-string Content-Encoding key' do
      let(:header_key) { Object.new }
      let(:headers) { { header_key => 'gzip' } }
      let(:body) do
        StringIO.new.tap { |io| Zlib::GzipWriter.wrap(io) { |gzip| gzip.write(html) } }.string
      end

      before do
        allow(header_key).to receive(:to_s).and_return('Content-Encoding')
      end

      it 'stringifies header keys before matching' do
        expect(decoded).to eq(html)
      end
    end

    context 'with corrupted gzip encoding' do
      let(:headers) { { 'content-encoding' => 'gzip' } }
      let(:body) { 'not gzip' }

      it 'raises MalformedResponse' do
        expect { decoded }.to raise_error(Html2rss::RequestService::MalformedResponse, /not valid gzip/)
      end
    end

    context 'with corrupted deflate encoding' do
      let(:headers) { { 'content-encoding' => 'deflate' } }
      let(:body) { 'not deflate' }

      it 'raises MalformedResponse' do
        expect { decoded }.to raise_error(Html2rss::RequestService::MalformedResponse, /not valid deflate/)
      end
    end

    context 'with br encoding' do
      let(:headers) { { 'content-encoding' => 'br' } }
      let(:body) { Brotli.deflate('any content') }

      it 'inflates labeled brotli body without requiring html sniff' do
        expect(decoded).to eq('any content')
      end
    end

    context 'with deflate encoding (zlib wrapped)' do
      let(:headers) { { 'content-encoding' => 'deflate' } }
      let(:body) { Zlib::Deflate.deflate(html) }

      it 'inflates the deflate body' do
        expect(decoded).to eq(html)
      end
    end

    context 'with deflate encoding (raw deflate without header)' do
      let(:headers) { { 'content-encoding' => 'deflate' } }
      let(:body) do
        deflater = Zlib::Deflate.new(Zlib::DEFAULT_COMPRESSION, -Zlib::MAX_WBITS)
        data = deflater.deflate(html, Zlib::FINISH)
        deflater.close
        data
      end

      it 'inflates the raw deflate body' do
        expect(decoded).to eq(html)
      end

      it 'closes the zlib and the fallback inflater', :aggregate_failures do # rubocop:disable RSpec/ExampleLength -- spies on both inflaters
        inflaters = []
        allow(Zlib::Inflate).to receive(:new).and_wrap_original do |new, bits|
          new.call(bits).tap { |inflater| inflaters << inflater }
        end

        expect(decoded).to eq(html)
        expect(inflaters).to contain_exactly(be_closed, be_closed)
      end
    end

    context 'with stacked deflate then gzip encodings' do
      let(:headers) { { 'content-encoding' => 'deflate, gzip' } }
      let(:body) do
        deflated = Zlib::Deflate.deflate(html)
        StringIO.new.tap { |io| Zlib::GzipWriter.wrap(io) { |gzip| gzip.write(deflated) } }.string
      end

      it 'inflates outermost encoding first' do
        expect(decoded).to eq(html)
      end
    end

    context 'with an unknown encoding listed before gzip' do
      let(:headers) { { 'content-encoding' => 'gzip, x-foo' } }
      let(:body) do
        StringIO.new.tap { |io| Zlib::GzipWriter.wrap(io) { |gzip| gzip.write(html) } }.string
      end

      it 'keeps the buffer when an encoding cannot inflate' do
        expect(decoded).to eq(html)
      end
    end
  end
end
