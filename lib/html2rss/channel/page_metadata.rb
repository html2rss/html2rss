# frozen_string_literal: true

module Html2rss
  class Channel
    ##
    # What a page states about itself as a channel, each fact read through ordered fallbacks where the first
    # non-blank candidate wins. Meta tags match by +name+ or +property+ alike, case-insensitively. Nothing is
    # downloaded, and JSON-LD is parsed only when an earlier candidate misses.
    class PageMetadata
      # An author longer than this is page copy, not a name.
      AUTHOR_MAX_LENGTH = 128
      # File extensions of video and audio, never a channel image.
      MEDIA_EXTENSIONS = %w[.mp4 .m4v .mov .webm .avi .mkv .mp3 .m4a .aac .ogg .oga .ogv .wav .flac].to_set.freeze
      # File names of tracking beacons and spacer images.
      BEACON_NAMES = %w[pixel beacon spacer blank track tracking].to_set.freeze
      # Meta keys naming the channel image, in order.
      IMAGE_META = %w[og:image:secure_url og:image twitter:image].freeze
      private_constant :AUTHOR_MAX_LENGTH, :MEDIA_EXTENSIONS, :BEACON_NAMES, :IMAGE_META

      # @param response [Html2rss::RequestService::Response]
      def initialize(response)
        @response = response
      end

      ##
      # A non-blank +<title>+ as written, so a feed titled from it keeps that title; else +og:title+,
      # +twitter:title+ or the first +h1+ without its site suffix ({SiteSuffix}); else the {#site_name}.
      #
      # @return [String, nil]
      def title
        document_title || fallback_title || site_name
      end

      # @return [String, nil] +og:description+, +twitter:description+, +description+, else JSON-LD +description+
      def description
        meta('og:description') || meta('twitter:description') || meta('description') || json_ld.description
      end

      # @return [String, nil] JSON-LD +publisher.name+, +og:site_name+, +application-name+, else
      #   +apple-mobile-web-app-title+
      def site_name
        json_ld.publisher_name || meta('og:site_name') || meta('application-name') ||
          meta('apple-mobile-web-app-title')
      end

      ##
      # +og:image:secure_url+, +og:image+, +twitter:image+, +link[rel=image_src]+, JSON-LD +image+, else the
      # best-scored {Icon}. References resolve against the page base; a non-http(s) URL, a beacon, a 1x1
      # placeholder or a video/audio file falls through to the next candidate.
      #
      # @return [Html2rss::Url, nil]
      def image
        IMAGE_META.lazy.filter_map { |key| web_image(meta(key)) }.first ||
          web_image(document.at_css('link[rel~="image_src"]')&.[]('href')) || web_image(json_ld.image) ||
          Icon.best(document, base_url)
      end

      # @return [String, nil] the root +lang+ as written, else +og:locale+, else JSON-LD +inLanguage+
      #   (both through {LanguageTag.normalize})
      def language
        root_language || LanguageTag.normalize(meta('og:locale')) || LanguageTag.normalize(json_ld.in_language)
      end

      ##
      # The first +a[rel=author]+ text, +dc.creator+, +author+, else the {#site_name}; a URL value or one over
      # 128 characters falls through to the next candidate.
      #
      # @return [String, nil]
      def author
        document.css('a[rel~="author"]').lazy.filter_map { |link| author_name(link.text) }.first ||
          author_name(meta('dc.creator')) || author_name(meta('author')) || author_name(site_name)
      end

      private

      def document
        @document ||= @response.html_response? ? @response.parsed_body : Nokogiri::HTML::Document.new
      end

      def base_url = @response.base_url

      def json_ld = @json_ld ||= JsonLd.new(document)

      def meta(key) = meta_index[key]

      # Every meta tag's squished, non-blank content by its downcased +property+ and +name+; the first wins.
      def meta_index
        @meta_index ||= document.css('meta[content]').each_with_object({}) do |tag, index|
          next if (content = StringUtil.squish(tag['content'])).empty?

          [tag['property'], tag['name']].each { |key| index[key.downcase] ||= content if key }
        end
      end

      def document_title = text_of(document.at_css('head > title'))

      def fallback_title
        title = meta('og:title') || meta('twitter:title') || text_of(document.at_css('h1'))
        title && SiteSuffix.strip(title)
      end

      def text_of(node) = StringUtil.stripped(StringUtil.squish(node&.text))

      def root_language
        lang = document.root&.[]('lang')
        lang if lang&.match?(/\S/)
      end

      def web_image(ref)
        url = Url.resolve_web(ref, base_url)
        return unless url

        path = url.path.to_s.downcase
        extension = File.extname(path)
        name = File.basename(path, extension)
        url unless MEDIA_EXTENSIONS.include?(extension) || BEACON_NAMES.include?(name) || name.include?('1x1')
      end

      def author_name(value)
        name = StringUtil.stripped(StringUtil.squish(value))
        name unless name.nil? || name.length > AUTHOR_MAX_LENGTH || name.match?(%r{\A(?:[a-z][a-z0-9+.-]*://|www\.)}i)
      end
    end
  end
end
