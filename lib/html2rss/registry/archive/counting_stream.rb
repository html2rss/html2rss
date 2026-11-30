# frozen_string_literal: true

module Html2rss
  module Registry
    module Archive
      ##
      # IO wrapper enforcing a byte limit while reading archive input. Forward seeks count the
      # bytes they skip, so skipped entry bodies cannot bypass the limit.
      #
      # @api private
      class CountingStream
        # @param io [IO]
        # @param limit [Integer]
        # @param label [String]
        # @param seekable [Boolean] whether +io+ supports +seek+ (false for gzip readers)
        def initialize(io, limit:, label:, seekable: true)
          @io = io
          @limit = limit
          @label = label
          @seekable = seekable
          @bytes = 0
        end

        ##
        # @param length [Integer, nil]
        # @param outbuf [String, nil]
        # @return [String, nil]
        def read(length = nil, outbuf = nil)
          chunk = @io.read(length, outbuf)
          track!(chunk.bytesize) unless chunk.nil?
          chunk
        end

        ##
        # @param offset [Integer]
        # @param whence [Integer]
        # @return [Integer, nil]
        def seek(offset, whence = IO::SEEK_SET)
          skipped = whence == IO::SEEK_SET ? offset - pos : offset
          track!(skipped) if skipped.positive?
          return @io.seek(offset, whence) if @seekable

          @io.read(skipped) if skipped.positive?
        end

        ##
        # @return [Integer]
        def rewind
          @bytes = 0
          @io.rewind
        end

        # @return [Integer]
        def pos = @io.pos

        # @return [Boolean]
        def eof? = @io.eof?

        # @return [void]
        def close = @io.close

        private

        def track!(count)
          @bytes += count
          return unless @bytes > @limit

          raise ArchiveError, "Archive exceeds max #{@label} bytes (#{@limit})"
        end
      end
    end
  end
end
