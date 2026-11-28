# frozen_string_literal: true

module Html2rss
  class AutoSource
    module ArticleRules
      ##
      # DOM-agnostic image URL selection (srcset sizing, CSS background urls).
      #
      # Uses string scans instead of Regexp: CodeQL rb/polynomial-redos flags the
      # prior patterns on uncontrolled HTML attributes, and length guards alone
      # do not clear the query.
      module Image
        # Skip absurdly large attributes before scanning.
        MAX_ATTR_CHARS = 4_096
        # Optional quoting around a CSS `url(...)` value.
        QUOTES = ['"', "'"].freeze
        # Srcset width/height descriptor suffix bytes (`w`, `h`).
        UNIT_BYTES = [119, 104].freeze
        # HTML/CSS whitespace bytes (space, tab, LF, CR, FF) treated as srcset token separators.
        WS_BYTES = [32, 9, 10, 13, 12].freeze
        # Path extensions that name a document, archive, audio or video file, never an image. Any other path
        # (extensionless, +.php+, +.aspx+, a version-like +photo-1.5x+) may serve an image.
        NON_IMAGE_EXTENSIONS = %w[
          pdf doc docx xls xlsx ppt pptx odt ods odp txt csv rtf epub
          zip rar 7z tar gz tgz
          mp3 wav ogg flac aac m4a mp4 mov webm avi mkv m4v
        ].freeze
        # Nodes whose +srcset+ is an image source.
        SRCSET_NODES = Set[:img, :source, :picture].freeze
        # ASCII `,`.
        COMMA = 44
        # ASCII `0`.
        ZERO = 48
        # ASCII `9`.
        NINE = 57

        class << self
          ##
          # A card's image URL, unresolved: srcset, then +img+ +src+, then CSS background, then a video poster
          # (the last resort, when the card has no other image).
          #
          # @param root [Html::SST::Node] the card
          # @return [String, nil]
          def from_card(root)
            nodes = root.each_node.to_a
            srcset_image(nodes) || nodes.lazy.filter_map { src_of(_1) }.first ||
              best_from_styles(nodes.filter_map { style_of(_1) }) || nodes.lazy.filter_map { poster_of(_1) }.first
          end

          ##
          # @param srcset_strings [Array<String>] raw srcset attribute values
          # @return [String, nil] URL of the largest width/height candidate; of equal ones, the later
          def largest_from_srcsets(srcset_strings)
            by_size = {}
            Array(srcset_strings).each { |srcset| merge_srcset!(by_size, srcset) }
            by_size[by_size.keys.max]
          end

          ##
          # @param src [String, nil] an image URL attribute, e.g. a video +poster+
          # @return [Boolean] whether it names a fetchable image: not blank, not an inline +data:+ URI,
          #   and its path is no document, archive, audio or video file
          def remote_src?(src) = src.to_s.match?(/\S/) && !src.start_with?('data:') && image_url?(src)

          ##
          # @param url [String] an image candidate
          # @return [Boolean] whether its path does not end in a document, archive, audio or video extension
          def image_url?(url)
            extension = File.extname(url.to_s.strip[/\A[^?#]*/]).delete_prefix('.').downcase
            !NON_IMAGE_EXTENSIONS.include?(extension)
          end

          ##
          # The one owner of which nodes carry a card image; {AutoSource::ArticleExtractor} reads its image from
          # these and the segmenter reads them to tell a card's own image from a neighbour's.
          #
          # @param node [Html::SST::Node]
          # @return [String, nil] the node's +img+ +src+ when fetchable
          def src_of(node) = (node.attrs.src if node.image? && remote_src?(node.attrs.src))

          # @param node [Html::SST::Node]
          # @return [String, nil] the +poster+ of a +video+ when fetchable
          def poster_of(node)
            poster = node.attrs.raw['poster'] if node.name == :video
            poster if remote_src?(poster)
          end

          # @param node [Html::SST::Node]
          # @return [String, nil] the node's +style+ when it holds a CSS +url+
          def style_of(node) = (node.attrs.style if node.attrs.style&.include?('url'))

          # @param node [Html::SST::Node]
          # @return [Boolean] whether the node carries an image by +src+, +srcset+, +poster+ or +style+
          def carrier?(node) = [src_of(node), poster_of(node), style_of(node), node.attrs.srcset].any?

          ##
          # @param style_strings [Array<String>] CSS style attribute values
          # @return [String, nil] longest non-data background url
          def best_from_styles(style_strings)
            Array(style_strings)
              .filter_map { |style| style_url(style) }
              .select { |src| remote_src?(src) }
              .max_by(&:size)
          end

          private

          def srcset_image(nodes)
            largest_from_srcsets(nodes.filter_map { |n| n.attrs.srcset if SRCSET_NODES.include?(n.name) })
          end

          def merge_srcset!(by_size, srcset)
            s = srcset.to_s
            return if s.length > MAX_ATTR_CHARS

            each_srcset_pair(s) do |url, size|
              next unless remote_src?(url)

              by_size[size] = url
            end
          end

          # URL token + `Nw`/`Nh` pairs. Commas may appear inside URLs; a candidate
          # boundary is whitespace before a width/height descriptor.
          # Scans bytes: every separator, digit and unit is ASCII, and UTF-8
          # continuation bytes (0x80+) never equal an ASCII byte, so byte offsets are safe.
          # `getbyte` returns nil past the end, which every predicate treats as no match.
          def each_srcset_pair(string) # rubocop:disable Metrics/MethodLength, Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
            i = 0
            len = string.bytesize
            while i < len
              i += 1 while sep?(string.getbyte(i))
              start = i
              i += 1 until ws?(string.getbyte(i)) || i >= len
              url = string.byteslice(start, i - start)

              i += 1 while ws?(string.getbyte(i))
              size_start = i
              i += 1 while digit?(string.getbyte(i))
              next unless i > size_start && UNIT_BYTES.include?(string.getbyte(i))

              yield url, string.byteslice(size_start, i - size_start).to_i
              i += 1
            end
          end

          def style_url(style)
            s = style.to_s
            return if s.length > MAX_ATTR_CHARS

            pos = s.index('url(')
            return unless pos

            extract_url_body(s, pos + 4)
          end

          def extract_url_body(string, index)
            quote = string[index]
            if QUOTES.include?(quote)
              slice_until(string, index + 1, quote)
            else
              slice_until(string, index, ')')
            end
          end

          def slice_until(string, start, closer)
            close = string.index(closer, start)
            string[start, close - start] if close
          end

          def sep?(byte) = ws?(byte) || byte == COMMA

          def ws?(byte) = WS_BYTES.include?(byte)

          def digit?(byte) = byte&.between?(ZERO, NINE)
        end
      end
    end
  end
end
