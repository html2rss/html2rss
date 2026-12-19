# frozen_string_literal: true

module Html2rss
  module Html
    ##
    # The one owner of what counts as a fetchable image URL and which attribute of an +img+ holds it: srcset
    # candidates, lazy-image attributes, placeholders. Reads attribute values only; nothing is requested, and no
    # card or DOM knowledge lives here.
    #
    # Uses string scans instead of Regexp: CodeQL rb/polynomial-redos flags the
    # prior patterns on uncontrolled HTML attributes, and length guards alone
    # do not clear the query.
    module ImageSource
      # Skip absurdly large attributes before scanning.
      MAX_ATTR_CHARS = 4_096
      # Path extensions that name a document, archive, audio or video file, never an image. Any other path
      # (extensionless, +.php+, +.aspx+, a version-like +photo-1.5x+) may serve an image.
      NON_IMAGE_EXTENSIONS = %w[
        pdf doc docx xls xlsx ppt pptx odt ods odp txt csv rtf epub
        zip rar 7z tar gz tgz
        mp3 wav ogg flac aac m4a mp4 mov webm avi mkv m4v
      ].freeze
      # Path extensions an attribute value may end in to count as a lazy image URL when no named attribute
      # holds one (Mozilla Readability's +_fixLazyImages+, Apache-2.0); narrower than a +src+ on purpose.
      LAZY_IMAGE_EXTENSIONS = %w[jpg jpeg png webp gif avif].freeze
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

      class << self
        ##
        # @param srcset_strings [Array<String>, String, nil] raw srcset attribute values
        # @return [String, nil] URL of the best fetchable candidate ({Srcset.best}): the widest, else the
        #   densest; of equal ones, the later
        def best_from_srcsets(srcset_strings)
          Srcset.best(Array(srcset_strings).flat_map { fetchable_candidates(_1) })&.url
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
        # The one owner of lazy-image attribute precedence. Following Mozilla Readability's lazy-image rules
        # (Apache-2.0): the first usable of +data-src+, +data-lazy-src+, +data-original+, the best +data-srcset+
        # candidate, then +src+. A placeholder (blank, +data:+ URI such as a short base64 gif, a spacer or 1x1
        # file) is never usable, so it loses to any real URL. The lazy attributes outrank a real +src+, as in
        # Readability, which copies them over it; kept so the same pages yield the same image.
        #
        # Only when +src+ is missing or a placeholder, any other attribute naming an image
        # ({any_attribute_image}) is the last resort; a real +src+ is never replaced by it. Readability's +lazy+
        # class would make it look past a real +src+ too; that is not ported, so the class adds nothing.
        #
        # @param attributes [#[], #each] reads attribute values by name and yields name and value pairs (an SST
        #   raw hash, a Nokogiri node)
        # @param src [String, nil] the +src+ attribute
        # @return [String, nil]
        def lazy_src(attributes, src)
          NoscriptImage::LAZY_SRC_ATTRIBUTES.each do |name|
            url = attributes[name].to_s.strip
            return url if remote_src?(url)
          end
          best_from_srcsets(attributes[NoscriptImage::LAZY_SRCSET_ATTRIBUTE]) ||
            (remote_src?(src) ? src.strip : any_attribute_image(attributes))
        end

        private

        # The first attribute, in document order, whose value is an image URL or a srcset of them, after
        # Readability's +_fixLazyImages+, narrowed to +data-*+ attributes ({LAZY_ATTRIBUTE_PREFIX}) that are
        # not tracking ({TRACKING_NAME_PARTS}). A value counts when it is one http(s) or relative URL token with
        # a +/+ whose path ends in {LAZY_IMAGE_EXTENSIONS}, or a srcset with a descriptor of such URLs; a longer
        # value than {MAX_ATTR_CHARS} is skipped. One pass, no regexp.
        def any_attribute_image(attributes)
          attributes.each do |name, value|
            next unless lazy_attribute?(name)

            url = attribute_image(value.to_s.strip)
            return url if url
          end
          nil
        end

        # A single image URL token, else the best candidate of a srcset that states descriptors.
        def attribute_image(value)
          return if value.length > MAX_ATTR_CHARS

          return value if value.count("\t\n\f\r ").zero? && lazy_image_url?(value)

          candidates = Srcset.parse(value)
          return unless candidates.any? { !_1.descriptor.empty? } && candidates.all? { lazy_image_url?(_1.url) }

          Srcset.best(candidates).url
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

        def fetchable_candidates(srcset) = Srcset.parse(srcset).select { remote_src?(_1.url) }

        # Whether the file name of +path+ marks a placeholder or beacon: a stem of {PLACEHOLDER_STEMS}, one
        # containing +1x1+, or a +spacer+/+beacon+ token of a longer stem.
        def placeholder_path?(path)
          stem = File.basename(path, '.*').downcase
          PLACEHOLDER_STEMS.include?(stem) || stem.match?(ONE_BY_ONE) ||
            stem.split(/[-_.]/).intersect?(%w[spacer beacon])
        end
      end
    end
  end
end
