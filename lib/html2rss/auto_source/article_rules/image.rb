# frozen_string_literal: true

module Html2rss
  class AutoSource
    module ArticleRules
      ##
      # DOM-agnostic image URL selection (srcset candidates, lazy-image attributes, CSS background urls).
      #
      # Uses string scans instead of Regexp: CodeQL rb/polynomial-redos flags the
      # prior patterns on uncontrolled HTML attributes, and length guards alone
      # do not clear the query.
      module Image # rubocop:disable Metrics/ModuleLength -- every image-source rule stays on one owner
        # Skip absurdly large attributes before scanning.
        MAX_ATTR_CHARS = 4_096
        # Optional quoting around a CSS `url(...)` value.
        QUOTES = ['"', "'"].freeze
        # Path extensions that name a document, archive, audio or video file, never an image. Any other path
        # (extensionless, +.php+, +.aspx+, a version-like +photo-1.5x+) may serve an image.
        NON_IMAGE_EXTENSIONS = %w[
          pdf doc docx xls xlsx ppt pptx odt ods odp txt csv rtf epub
          zip rar 7z tar gz tgz
          mp3 wav ogg flac aac m4a mp4 mov webm avi mkv m4v
        ].freeze
        # Nodes whose +srcset+ is an image source.
        SRCSET_NODES = Set[:img, :source, :picture].freeze
        # Attributes holding a lazy-loaded image URL, tried in this order before +src+.
        # The names are owned by {Html::NoscriptImage}, which replaces them with the noscript twin's source.
        LAZY_SRC_ATTRIBUTES = Html::NoscriptImage::LAZY_SRC_ATTRIBUTES
        # Path extensions an attribute value may end in to count as a lazy image URL when no named attribute
        # holds one (Mozilla Readability's +_fixLazyImages+, Apache-2.0); narrower than a +src+ on purpose.
        LAZY_IMAGE_EXTENSIONS = %w[jpg jpeg png webp gif avif].freeze
        # Attribute holding a lazy-loaded srcset, tried after {LAZY_SRC_ATTRIBUTES}.
        LAZY_SRCSET_ATTRIBUTE = Html::NoscriptImage::LAZY_SRCSET_ATTRIBUTE
        # Prefix of the attributes {any_attribute_image} reads; every other name (+title+, +id+, +aria-*+, +href+,
        # +on*+) is no lazy image source.
        LAZY_ATTRIBUTE_PREFIX = 'data-'
        # Name parts (lowercase) of tracking attributes {any_attribute_image} skips.
        TRACKING_NAME_PARTS = %w[track pixel beacon analytics].freeze
        # File name stems (lowercase) of blank placeholders and tracking beacons; a stem containing +1x1+ or a
        # +-+/+_+/+.+ separated +spacer+ or +beacon+ token is one too.
        PLACEHOLDER_STEMS = %w[blank pixel spacer beacon transparent clear].freeze
        # A +1x1+ size token: not part of a longer number (+1921x1080+, +201x113+, +721x1+ are photos).
        ONE_BY_ONE = /(?<!\d)1x1(?!\d)/
        # Value prefixes that are no fetchable image: inline data, a fragment, a script or blank page.
        UNFETCHABLE_PREFIXES = %w[data: about: javascript: #].freeze
        # Longest width/height attribute read as a number; anything longer is not judged.
        MAX_DIMENSION_DIGITS = 9
        # Smallest and largest width/height ratio an image may declare (Mozilla Readability, Apache-2.0).
        ASPECT_RATIOS = (0.1..10)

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
          # @return [String, nil] URL of the best fetchable candidate ({Html::Srcset.best}): the widest, else the
          #   densest; of equal ones, the later
          def best_from_srcsets(srcset_strings)
            Html::Srcset.best(Array(srcset_strings).flat_map { fetchable_candidates(_1) })&.url
          end

          ##
          # @param src [String, nil] an image URL attribute, e.g. a video +poster+
          # @return [Boolean] whether it names a fetchable image: not blank, not an inline +data:+ URI, a +#+
          #   fragment or an +about:+ or +javascript:+ URL,
          #   and its path is no document, archive, audio or video file
          def remote_src?(src)
            value = src.to_s.strip
            !value.empty? && !value.downcase.start_with?(*UNFETCHABLE_PREFIXES) && image_url?(value)
          end

          ##
          # @param url [String] an image candidate
          # @return [Boolean] whether its path does not end in a document, archive, audio or video extension and
          #   does not name a spacer, blank, 1x1, pixel or beacon image
          def image_url?(url)
            path = url.to_s.strip[/\A[^?#]*/]
            !NON_IMAGE_EXTENSIONS.include?(File.extname(path).delete_prefix('.').downcase) && !placeholder_path?(path)
          end

          ##
          # The one owner of which nodes carry a card image; {AutoSource::ArticleExtractor} reads its image from
          # these and the segmenter reads them to tell a card's own image from a neighbour's.
          #
          # @param node [Html::SST::Node]
          # @return [String, nil] the node's +img+ source ({lazy_src}) when fetchable and its declared size is
          #   plausible ({plausible_size?}); for a lazy source a single-pixel size is no judgment, as it describes
          #   the placeholder, but the aspect-ratio bound still applies
          def src_of(node)
            return unless node.image?

            src = node.attrs.src
            url = lazy_src(node.attrs.raw, src)
            url if plausible_size?(node, single_pixel: url == src)
          end

          ##
          # The one owner of lazy-image attribute precedence. Following Mozilla Readability's lazy-image rules
          # (Apache-2.0): the first usable of +data-src+, +data-lazy-src+, +data-original+, the best +data-srcset+
          # candidate, then +src+. A placeholder (blank, +data:+ URI such as a short base64 gif, a spacer or 1x1
          # file) is never usable, so it loses to any real URL. The lazy attributes outrank a real +src+, as in
          # Readability, which copies them over it; kept so the same pages yield the same image.
          #
          # Only when +src+ is missing or a placeholder, any other attribute naming an image ({any_attribute_image})
          # is the last resort; a real +src+ is never replaced by it. Readability's +lazy+ class would make it
          # look past a real +src+ too; that is not ported, so the class adds nothing.
          #
          # @param attributes [#[], #each] reads attribute values by name and yields name and value pairs (an SST
          #   raw hash, a Nokogiri node)
          # @param src [String, nil] the +src+ attribute
          # @return [String, nil]
          def lazy_src(attributes, src)
            LAZY_SRC_ATTRIBUTES.each do |name|
              url = attributes[name].to_s.strip
              return url if remote_src?(url)
            end
            best_from_srcsets(attributes[LAZY_SRCSET_ATTRIBUTE]) ||
              (remote_src?(src) ? src.strip : any_attribute_image(attributes))
          end

          ##
          # The first attribute, in document order, whose value is an image URL or a srcset of them, after
          # Readability's +_fixLazyImages+, narrowed to +data-*+ attributes ({LAZY_ATTRIBUTE_PREFIX}) that are
          # not tracking ({TRACKING_NAME_PARTS}). A value counts when it is one http(s) or relative URL token with
          # a +/+ whose path ends in {LAZY_IMAGE_EXTENSIONS}, or a srcset with a descriptor of such URLs; a longer
          # value than {MAX_ATTR_CHARS} is skipped. One pass, no regexp.
          #
          # @param attributes [#each] yields name and value pairs
          # @return [String, nil]
          def any_attribute_image(attributes)
            attributes.each do |name, value|
              next unless lazy_attribute?(name)

              url = attribute_image(value.to_s.strip)
              return url if url
            end
            nil
          end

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
          # Width and height attributes only, never a request: an +img+ declaring both and being a single pixel
          # (a tracking beacon) or having an aspect ratio outside {ASPECT_RATIOS} (a divider line, a skyscraper
          # banner) is no content image. An undeclared or non-numeric dimension is not judged.
          #
          # @param node [Html::SST::Node]
          # @param single_pixel [Boolean] whether a single-pixel size rules the image out; +false+ for a lazy
          #   source, whose placeholder is often 1x1
          # @return [Boolean]
          def plausible_size?(node, single_pixel: true)
            width, height = declared_size(node)
            return true unless width

            !(single_pixel && width <= 1 && height <= 1) && ASPECT_RATIOS.cover?(width.fdiv(height))
          end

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

          # A single image URL token, else the best candidate of a srcset that states descriptors.
          def attribute_image(value)
            return if value.length > MAX_ATTR_CHARS

            return value if value.count("\t\n\f\r ").zero? && lazy_image_url?(value)

            candidates = Html::Srcset.parse(value)
            return unless candidates.any? { !_1.descriptor.empty? } && candidates.all? { lazy_image_url?(_1.url) }

            Html::Srcset.best(candidates).url
          end

          def lazy_attribute?(name)
            name = name.downcase
            name.start_with?(LAZY_ATTRIBUTE_PREFIX) && TRACKING_NAME_PARTS.none? { name.include?(_1) }
          end

          # A fetchable http(s) or relative URL with a +/+ whose path ends in one of {LAZY_IMAGE_EXTENSIONS}.
          def lazy_image_url?(url)
            path = url[/\A[^?#]*/]
            url.include?('/') && web_or_relative?(url) && remote_src?(url) &&
              LAZY_IMAGE_EXTENSIONS.include?(File.extname(path).delete_prefix('.').downcase)
          end

          # Whether +url+ has no scheme other than +http+ or +https+ (a colon before any slash is a scheme).
          def web_or_relative?(url)
            colon = url.index(':')
            slash = url.index('/')
            colon.nil? || (slash && slash < colon) || url.downcase.start_with?('http://', 'https://')
          end

          def srcset_image(root)
            nodes = root.find_all { |n| SRCSET_NODES.include?(n.name) && (n.name != :img || plausible_size?(n)) }
            best_from_srcsets(nodes.map { |n| n.attrs.srcset })
          end

          # @return [Array<Integer>, nil] width and height when the node declares both as positive numbers
          def declared_size(node)
            width = dimension(node.attrs.raw['width'])
            height = dimension(node.attrs.raw['height'])
            [width, height] if width&.positive? && height&.positive?
          end

          def fetchable_candidates(srcset) = Html::Srcset.parse(srcset).select { remote_src?(_1.url) }

          # An absent or non-decimal dimension (+auto+, +50%+) is nil; a +px+ suffix is ignored.
          def dimension(value)
            number = value.to_s.strip.delete_suffix('px')
            Integer(number, 10, exception: false) if number.length <= MAX_DIMENSION_DIGITS
          end

          # Whether the file name of +path+ marks a placeholder or beacon: a stem of {PLACEHOLDER_STEMS}, one
          # containing +1x1+, or a +spacer+/+beacon+ token of a longer stem.
          def placeholder_path?(path)
            stem = File.basename(path, '.*').downcase
            PLACEHOLDER_STEMS.include?(stem) || stem.match?(ONE_BY_ONE) ||
              stem.split(/[-_.]/).intersect?(%w[spacer beacon])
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
        end
      end
    end
  end
end
