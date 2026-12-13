# frozen_string_literal: true

require 'brotli'
require 'stringio'
require 'zlib'

module Html2rss
  class RequestService
    # Decodes gzip/brotli bodies when Content-Encoding is missing or the type is octet-stream.
    # Every inflater streams into a buffer bounded by the caller's limit, so a decompression bomb
    # raises {ResponseTooLarge} before its full inflated body is allocated.
    class CompressedBody
      # Gzip stream magic (RFC 1952).
      GZIP_MAGIC = [0x1F, 0x8B].pack('C*').freeze
      # HTML prefix for unlabeled brotli trial decode. Same object as {Response::HTML_BODY_SNIFF}.
      HTML_BODY_SNIFF = Response::HTML_BODY_SNIFF
      # Inflated bytes produced per step, so the limit is checked well before a bomb fills memory.
      CHUNK_BYTES = 64 * 1024

      # @param body [String, nil] raw response body
      # @param headers [Hash] response headers (Content-Encoding / Content-Type)
      # @param limit [Integer] maximum inflated size in bytes
      # @return [String, nil] decoded body when compressed; otherwise the original body
      # @raise [ResponseTooLarge] when inflating would exceed +limit+
      def self.decode(body, headers: {}, limit: Policy::MAX_FEED_RESPONSE_BYTES)
        raw = body.to_s.b
        new(raw, headers, limit).decoded_body || body
      end

      # @param raw [String] binary response body
      # @param headers [Hash] response headers (Content-Encoding / Content-Type)
      # @param limit [Integer] maximum inflated size in bytes
      def initialize(raw, headers, limit)
        @raw = raw
        @headers = headers
        @limit = limit
      end
      private_class_method :new

      # @return [String, nil] inflated body, or nil when the bytes are not a recognized stream
      def decoded_body
        decode_labeled || decode_unlabeled
      end

      private

      def decode_labeled
        encodings = content_encodings
        return if encodings.empty?

        encodings.reverse.reduce(@raw) { |buffer, encoding| inflate(buffer, encoding) || buffer }
      end

      def decode_unlabeled
        return uncompress_gzip(@raw) if @raw.start_with?(GZIP_MAGIC)
        return unless octet_stream?

        inflated = try_brotli(@raw)
        inflated if inflated&.match?(HTML_BODY_SNIFF)
      end

      def inflate(raw, encoding)
        case encoding
        when 'gzip' then uncompress_gzip(raw)
        when 'br' then try_brotli(raw)
        when 'deflate' then inflate_deflate(raw)
        end
      rescue Zlib::Error, Brotli::Error, ArgumentError
        nil
      end

      # zlib-wrapped deflate first; servers that send raw deflate fall back to a headerless stream.
      def inflate_deflate(raw)
        inflate_zlib(raw, Zlib::MAX_WBITS)
      rescue Zlib::DataError
        inflate_zlib(raw, -Zlib::MAX_WBITS)
      end

      def inflate_zlib(raw, window_bits)
        inflater = Zlib::Inflate.new(window_bits)
        buffer = +''.b
        inflater.inflate(raw) { |chunk| append(buffer, chunk) }
        buffer if inflater.finished?
      ensure
        inflater&.close
      end

      def uncompress_gzip(raw)
        Zlib::GzipReader.wrap(StringIO.new(raw)) do |gzip|
          buffer = +''.b
          while (chunk = gzip.read(CHUNK_BYTES))
            append(buffer, chunk)
          end
          buffer
        end
      rescue Zlib::Error
        nil
      end

      def try_brotli(raw)
        decompressor = Brotli::Decompressor.new
        buffer = append(+''.b, decompressor.process(raw, output_buffer_limit: CHUNK_BYTES))
        until decompressor.can_accept_more_data || decompressor.finished?
          append(buffer, decompressor.process('', output_buffer_limit: CHUNK_BYTES))
        end
        buffer if decompressor.finished?
      rescue Brotli::Error, ArgumentError
        nil
      end

      def append(buffer, chunk)
        raise ResponseTooLarge, "Response exceeded #{@limit} bytes" if buffer.bytesize + chunk.bytesize > @limit

        buffer << chunk.b
      end

      def content_encodings
        header('content-encoding')
          .to_s
          .split(',')
          .map { |val| val.strip.downcase }
          .reject(&:empty?)
      end

      def octet_stream?
        header('content-type').to_s.downcase.include?('application/octet-stream')
      end

      def header(name)
        @headers.find { |key, _value| key.to_s.casecmp?(name) }&.last
      end
    end
  end
end
