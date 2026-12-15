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
      module Image # rubocop:disable Metrics/ModuleLength
        # Skip absurdly large attributes before scanning.
        MAX_ATTR_CHARS = 4_096
        # Optional quoting around a CSS `url(...)` value.
        QUOTES = ['"', "'"].freeze
        # Srcset width/height descriptor suffix bytes (`w`, `h`).
        UNIT_BYTES = [119, 104].freeze
        # Srcset descriptor suffix bytes: the sizing units plus `x` (pixel density).
        DESCRIPTOR_UNIT_BYTES = [*UNIT_BYTES, 120].freeze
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
        # ASCII `.`.
        DOT = 46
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
            srcset_image(root) || root.each_node.filter_map { |n| src_of(n) }.first ||
              best_from_styles(root.each_node.map { |n| style_of(n) }) ||
              root.each_node.filter_map { |n| poster_of(n) }.first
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

          ##
          # Tokenizes a +srcset+ attribute into candidates. Commas may appear inside URLs: a candidate's URL is the
          # whitespace-delimited token (trailing commas end a descriptor-less candidate) and its descriptor is the
          # next token, up to whitespace or a comma. Scans bytes: separators are ASCII and UTF-8 continuation bytes
          # (0x80+) never equal one, so byte offsets are safe; `getbyte` is nil past the end, which matches nothing.
          # Known limitation: a junk token after a descriptor (`/a.jpg 1x foo`) reads as its own candidate.
          #
          # @param string [String] raw srcset attribute value
          # @yieldparam url [String] the candidate URL, unresolved
          # @yieldparam descriptor [String] the descriptor, empty when the candidate has none
          # @return [void]
          def each_srcset_candidate(string) # rubocop:disable Metrics/MethodLength, Metrics/AbcSize
            i = 0
            while i < string.bytesize
              i = skip(string, i) { sep?(_1) }
              url_end = skip(string, i) { !ws?(_1) }
              url = string.byteslice(i, url_end - i)
              i = url_end
              if url.end_with?(',')
                url = url.delete_suffix(',') while url.end_with?(',')
                descriptor = ''
                valid = true
              else
                from = skip(string, i) { ws?(_1) }
                i = skip(string, from) { !ws?(_1) && _1 != COMMA }
                descriptor = string.byteslice(from, i - from)
                i, valid = skip_extra_descriptors(string, i, descriptor)
              end
              yield url, descriptor if valid && !url.empty?
            end
          end

          ##
          # @param token [String]
          # @return [Boolean] whether +token+ is a width, height or pixel-density descriptor: digits with at most one
          #   dot (+480w+, +1.5x+, +.5x+; +100h+ is legacy)
          def srcset_descriptor?(token)
            number = token.chop
            DESCRIPTOR_UNIT_BYTES.include?(token.getbyte(-1)) && number.count('.') <= 1 &&
              number.bytes.any? { digit?(_1) } && number.bytes.all? { digit?(_1) || _1 == DOT }
          end

          private

          def srcset_image(root)
            largest_from_srcsets(root.find_all { |n| SRCSET_NODES.include?(n.name) }.map { |n| n.attrs.srcset })
          end

          def merge_srcset!(by_size, srcset)
            s = srcset.to_s
            return if s.length > MAX_ATTR_CHARS

            each_srcset_pair(s) do |url, size|
              next unless remote_src?(url)

              by_size[size] = url
            end
          end

          # URL token + `Nw`/`Nh` pairs (whole numbers); candidates with any other descriptor are skipped.
          def each_srcset_pair(string)
            each_srcset_candidate(string) do |url, descriptor|
              size = descriptor.chop
              next unless srcset_descriptor?(descriptor) && UNIT_BYTES.include?(descriptor.getbyte(-1))
              next unless size.bytes.all? { digit?(_1) }

              yield url, size.to_i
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

          # Index of the first byte at or after +index+ that fails the block, or the end of +string+.
          def skip(string, index)
            index += 1 while index < string.bytesize && yield(string.getbyte(index))
            index
          end

          # Consumes descriptors that follow a candidate's first one without a comma. Returns the index after them and
          # whether the combination is valid (WHATWG): each unit at most once, +x+ alone, +h+ only beside +w+. A lone
          # +h+ stays valid (legacy sizing). Invalid candidates are dropped with their stray tokens.
          def skip_extra_descriptors(string, index, first)
            units = [first[-1]]
            loop do
              from = skip(string, index) { ws?(_1) }
              to = skip(string, from) { !ws?(_1) && _1 != COMMA }
              token = string.byteslice(from, to - from)
              return [index, coherent_units?(units)] unless srcset_descriptor?(token)

              units << token[-1]
              index = to
            end
          end

          def coherent_units?(units)
            units.size == 1 || units.sort == %w[h w]
          end

          def sep?(byte) = ws?(byte) || byte == COMMA

          def ws?(byte) = WS_BYTES.include?(byte)

          def digit?(byte) = byte&.between?(ZERO, NINE)
        end
      end
    end
  end
end
