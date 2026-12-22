# frozen_string_literal: true

require 'zlib'

module Html2rss
  ##
  # Article is a simple data object representing an article extracted from a page.
  #
  # Article owns the title via {Article::Title}. Every title is whitespace-collapsed; callers that extract titles
  # from heuristic card markup compose them first ({Title.compose}), with the page language they hold. Configured
  # selector titles and publisher-declared headlines (feeds, structured data) stay verbatim.
  #
  # Description and enclosure wire presentation live in {FeedBuilder::ItemPresentation}.
  class Article # rubocop:disable Metrics/ClassLength -- one reader per article attribute
    # Allowed article attributes accepted by the value object constructor.
    PROVIDED_KEYS = %i[id title description url image author guid published_at enclosures categories scraper].freeze
    # Separator used to build deterministic deduplication fingerprints.
    DEDUP_FINGERPRINT_SEPARATOR = '#!/'
    # Sentinel object used to pre-initialize instance variables in the constructor.
    # This ensures all Article instances share the exact same object shape (Ruby 3.3+ optimization),
    # preventing performance warnings and slower instance variable access due to shape transitions
    # when attributes are lazily/conditionally accessed in different sequences.
    NOT_SET = Object.new.freeze

    # Unicode tag characters (U+E0000 to U+E007F) are invisible and legal XML: they carry hidden instructions
    # ("ASCII smuggling"). Group 1 keeps the emoji tag sequences of the England, Scotland and Wales flags, which
    # are real content; a black flag followed by any other tags is stripped.
    TAG_CHARACTERS = /(\u{1F3F4}(?:\u{E0067}\u{E0062}(?:\u{E0065}\u{E006E}\u{E0067}|\u{E0073}\u{E0063}\u{E0074}|
      \u{E0077}\u{E006C}\u{E0073})\u{E007F}))|[\u{E0000}-\u{E007F}]/x
    # Every tag character encodes in UTF-8 as F3 A0 xx (U+E0000 is F3 A0 80 80, U+E007F is F3 A0 81 BF), so text
    # without that prefix is passed over without running the regex.
    TAG_PREFIX = [0xF3, 0xA0].pack('C*').freeze
    private_constant :TAG_CHARACTERS, :TAG_PREFIX

    # @param id [String, nil] stable article identifier
    # @param title [String, nil] article headline
    # @param description [String, nil] raw extracted description/content (not feed-rendered HTML)
    # @param url [String, Html2rss::Url, nil] canonical article URL
    # @param image [String, Html2rss::Url, nil] image URL for description / JSON Feed +image+; without one, the
    #   first image file among +enclosures+ ({Enclosure#image?}) is the item image
    # @param author [String, nil] author name
    # @param guid [String, Array, nil] explicit GUID override
    # @param published_at [String, Time, DateTime, nil] publication timestamp
    # @param enclosures [Array<Hash{Symbol => Object}>, nil] enclosure attribute hashes
    # @param categories [Array<String>, nil] category labels
    # @param scraper [Class, nil] scraper class that produced the article
    # @param media [Boolean, nil] whether the item is an audio/video object (not an article)
    # rubocop:disable-next Metrics/ParameterLists -- twelve article inputs stay explicit
    def initialize(id: nil, title: nil, description: nil, url: nil, image: nil, author: nil, guid: nil,
                   published_at: nil, enclosures: nil, categories: nil, scraper: nil, media: nil)
      title = Title.collapse(without_tag_characters(title))
      description, author = [description, author].map { without_tag_characters(_1) }
      image = first_image(enclosures) unless present?(image)
      @to_h = { id:, title:, description:, url:, image:, author:, guid:, published_at:,
                enclosures:, categories:, scraper:, media: }.compact.transform_values { freeze_option(_1) }.freeze

      @url = @image = @guid = @enclosures = @categories = @published_at = NOT_SET
    end

    # Sole owner of the "an item needs a URL" rule: auto-source ({#valid?}) and selector items
    # ({Html2rss::Selectors#each}) both admit only linked articles.
    # @return [Boolean] true when the article carries a URL
    def linked? = !url.to_s.empty?

    # Checks if the article is valid based on the presence of URL, ID, and either title or description.
    # @return [Boolean] True if the article is valid, otherwise false.
    def valid?
      linked? && (!title.to_s.empty? || !description.to_s.empty?) && !id.to_s.empty?
    end

    # @param value [DateTime, String, nil] replacement publication timestamp
    # @return [Article] a copy of this article carrying +value+ as published_at
    def with_published_at(value) = self.class.new(**@to_h, published_at: value)

    # @param value [String, nil] replacement author name
    # @return [Article] a copy of this article carrying +value+ as author
    def with_author(value) = self.class.new(**@to_h, author: value)

    # @param value [String, Html2rss::Url, nil] replacement image URL
    # @return [Article] a copy of this article carrying +value+ as image
    def with_image(value) = self.class.new(**@to_h, image: value)

    # @param value [Array<String>] replacement category labels
    # @return [Article] a copy of this article carrying +value+ as categories
    def with_categories(value) = self.class.new(**@to_h, categories: value)

    # @param new_url [String, Html2rss::Url] replacement article URL
    # @param follow_id [Boolean] move an id derived from the old URL (its path or the whole URL) to +new_url+;
    #   opt-in, because it changes the guid ({FeedPipeline} item-URL cleanup is the one caller that asks)
    # @return [Article] a copy of this article carrying +new_url+
    def with_url(new_url, follow_id: false)
      self.class.new(**@to_h, url: new_url, id: follow_id ? id_for(new_url) : id)
    end

    # Folds a later copy of the same article into this one: every field this copy carries wins
    # (title, date, guid, description, scraper), and the other copy fills only the fields it lacks.
    #
    # @param other [Article] another copy of this article (same {Url#article_identity})
    # @return [Article] self when +other+ adds nothing, else a copy carrying the filled fields
    def merge(other)
      filled = other.provided.reject { |key, _| present?(@to_h[key]) }
      filled.empty? ? self : self.class.new(**@to_h, **filled)
    end

    # @return [String, nil] stable article identifier
    def id = blank_string_to_nil(@to_h[:id])

    # @return [Boolean] whether the scraper marked this item as an audio/video object
    def media? = @to_h[:media] == true

    # @return [String, nil] whitespace-collapsed title; +Kicker: Headline+ without noise when composed
    def title = @to_h[:title]

    # Raw extracted description — feed HTML enrichment is {FeedBuilder::ItemPresentation.description_for}.
    #
    # @return [String, nil]
    def description = blank_string_to_nil(@to_h[:description])

    # @return [Url, nil]
    def url
      return @url unless @url == NOT_SET

      @url = http_url(@to_h[:url]) || Url.sanitize(@to_h[:url])
    end

    # The item image a feed reader and the description's +img+ load: an http(s) URL ({Url#web?}), never an
    # +ftp:+ or +mailto:+ one.
    #
    # @return [Url, nil]
    def image
      return @image unless @image == NOT_SET

      @image = Url.sanitize(@to_h[:image]).then { _1 if _1&.web? }
    end

    # @return [String, nil]
    def author = blank_string_to_nil(@to_h[:author])

    # Generates a unique identifier based on the URL and ID using CRC32.
    # @return [String]
    def guid
      return @guid unless @guid == NOT_SET

      @guid = Zlib.crc32(fetch_guid).to_s(36).encode('utf-8')
    end

    ##
    # Returns a deterministic fingerprint used to detect duplicate articles.
    #
    # @return [String, Integer]
    def deduplication_fingerprint
      dedup_from_url || dedup_from_id || dedup_from_guid || hash
    end

    # The item's downloadable files ({Enclosure#file?}): a watch or player page, stream playlist or Flash player
    # is never an enclosure, so neither feed format ships one.
    #
    # @return [Array<Html2rss::Article::Enclosure>] normalized enclosure objects
    def enclosures
      return @enclosures unless @enclosures == NOT_SET

      @enclosures = Array(@to_h[:enclosures])
                    .map { |enclosure| Enclosure.new(**enclosure) }
                    .select(&:file?)
                    .freeze
    end

    # @return [Array<String>] normalized, unique category names
    def categories
      return @categories unless @categories == NOT_SET

      @categories = @to_h[:categories].dup.to_a.tap do |categories|
        categories.map! { |category| without_tag_characters(category.to_s).strip }
        categories.reject!(&:empty?)
        categories.uniq!
      end.freeze
    end

    # Parses and returns the published_at time; text that fails the date gate or bounds yields nil
    # ({PublishedAt}).
    # @return [DateTime, nil]
    def published_at
      return @published_at unless @published_at == NOT_SET

      @published_at = PublishedAt.parse(@to_h[:published_at], guessed: false)
    end

    # @return [Class, nil] scraper class that produced this article
    def scraper
      @to_h[:scraper]
    end

    protected

    # @return [Hash{Symbol => Object}] the constructor payload, for {#merge}
    def provided = @to_h

    private

    # The item image of an article that declares none: its first image file, which stays an enclosure.
    def first_image(enclosures)
      Array(enclosures).each do |enclosure|
        file = Enclosure.new(**enclosure)
        return file.url if file.image?
      end
      nil
    end

    # The one place text enters an article: title, description, author and categories lose tag characters here,
    # so junk checks, deduplication, filters and every feed and payload format see the stripped text.
    #
    # @param value [Object]
    # @return [Object] +value+ without tag characters when it is a UTF-8 String; anything else, text without any,
    #   and text that is not valid UTF-8 (binary, broken bytes) is returned as the same object
    def without_tag_characters(value)
      return value unless value.is_a?(String) && tag_bytes?(value)

      value.gsub(TAG_CHARACTERS, '\\1')
    end

    # ASCII text and text without the tag prefix skip the regex; invalid or non-UTF-8 text is left alone, since a
    # UTF-8 pattern cannot read it.
    def tag_bytes?(text)
      !text.ascii_only? && text.encoding == Encoding::UTF_8 && text.valid_encoding? && text.b.include?(TAG_PREFIX)
    end

    def present?(value)
      case value
      when String, Array then !value.empty?
      else !value.nil?
      end
    end

    # A {Url} is always normalized; http(s) ones need no re-parse. Others go through +Url.sanitize+.
    def http_url(value)
      value if value.is_a?(Url) && value.web?
    end

    ##
    # Marshal only the constructor payload so lazy +NOT_SET+ sentinels do not break
    # {FeedResult} cache round-trips.
    #
    # @return [Hash{Symbol => Object}]
    def marshal_dump = @to_h

    ##
    # @param payload [Hash{Symbol => Object}] constructor options from {#marshal_dump}
    # @return [void]
    def marshal_load(payload)
      initialize(**payload)
    end

    def freeze_option(value)
      case value
      when String then value.dup.freeze
      when Array then freeze_array_option(value)
      when Hash then value.transform_values { freeze_option(_1) }.freeze
      else value
      end
    end

    def freeze_array_option(value)
      value.map do |entry|
        entry.is_a?(Hash) ? entry.transform_values { freeze_option(_1) }.freeze : freeze_option(entry)
      end.freeze
    end

    # An id extraction derived from the old URL (its path, or the whole URL) follows the new URL; any other
    # id (a DOM id, a feed id) stays. An unchanged path or URL keeps its id, so its guid does not move.
    def id_for(new_url)
      return id unless url && (target = Url.resolve_web(new_url))

      case id
      when url.path then target.path
      when @to_h[:url].to_s then target.to_s
      else id
      end
    end

    def dedup_from_url
      return unless (value = url)

      upcase_escapes([value.to_s, id].compact.join(DEDUP_FINGERPRINT_SEPARATOR))
    end

    def dedup_from_id
      return if id.to_s.empty?

      id
    end

    def dedup_from_guid
      value = guid
      return if value.to_s.empty?

      [value, title, description].compact.join(DEDUP_FINGERPRINT_SEPARATOR)
    end

    def fetch_guid
      guid = @to_h[:guid].map { |s| s.to_s.strip }.reject(&:empty?).join if @to_h[:guid].is_a?(Array)

      guid || upcase_escapes([url, id].join('#!/'))
    end

    # {Url#to_s} keeps the case of percent-escapes as the page wrote them (WHATWG); GUIDs and dedup keys read
    # +%d9%81+ as +%D9%81+, as earlier releases did, so a feed reader does not see every such item as new.
    def upcase_escapes(text) = text.gsub(/%\h\h/, &:upcase)

    def blank_string_to_nil(value)
      value if !value.is_a?(String) || StringUtil.present?(value)
    end
  end
end
