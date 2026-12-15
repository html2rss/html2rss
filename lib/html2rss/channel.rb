# frozen_string_literal: true

require 'time'

module Html2rss
  Channel = Data.define(
    :title, :url, :description, :language, :ttl, :last_build_date, :image, :author, :categories, :explicit, :icon
  )

  ##
  # Materialized channel metadata for feed builders and {FeedResult}.
  #
  # Extract once via {Channel.from_response}; builders consume this value object and
  # do not own channel extraction. Safe to Marshal (no Response / Nokogiri retained).
  # Strings and image URL are normalized and frozen at construction (including Marshal load).
  #
  # Config overrides always win. Otherwise the title, description, image, language and author come from the
  # page through {PageMetadata}'s ordered fallbacks; the author prefers the followed native feed's author
  # ({Syndication::ChannelFacts}) over the page. Categories and the explicit flag come only from that feed,
  # when it states them.
  #
  # @!attribute [r] title
  #   @return [String]
  # @!attribute [r] url
  #   @return [Html2rss::Url]
  # @!attribute [r] description
  #   @return [String]
  # @!attribute [r] language
  #   @return [String, nil]
  # @!attribute [r] ttl
  #   @return [Integer]
  # @!attribute [r] last_build_date
  #   @return [Time]
  # @!attribute [r] image
  #   @return [Html2rss::Url, nil]
  # @!attribute [r] author
  #   @return [String, nil]
  # @!attribute [r] categories
  #   @return [Array<Array<String>>] each category followed by its subcategories (empty when unstated)
  # @!attribute [r] explicit
  #   @return [Boolean, nil] whether the content is declared explicit; nil when unstated
  # @!attribute [r] icon
  #   @return [Html2rss::Url, nil] the page's best-scored link icon; never the {#image}, which podcast
  #     directories require to be large artwork
  class Channel
    # No overrides: shared, so resolving a page's language allocates no default Hash.
    NO_OVERRIDES = {}.freeze
    private_constant :NO_OVERRIDES

    # Fallback RSS ttl (in minutes) when no cache directives are present.
    DEFAULT_TTL_MINUTES = 360
    # Description template used when no explicit or discovered description exists.
    DEFAULT_DESCRIPTION_TEMPLATE = 'Latest items from %<url>s'
    private_constant :DEFAULT_TTL_MINUTES, :DEFAULT_DESCRIPTION_TEMPLATE

    class << self
      ##
      # Materializes channel attributes from an HTTP response and optional overrides.
      #
      # @param response [Html2rss::RequestService::Response]
      # @param overrides [Hash{Symbol => Object}] optional overrides for channel attributes
      # @param feed [Html2rss::Syndication::ChannelFacts, nil] what the followed native feed states
      # @return [Html2rss::Channel]
      def from_response(response, overrides: {}, feed: nil) # rubocop:disable Metrics/MethodLength -- one line per member
        page = PageMetadata.new(response)
        new(
          title: title_for(response, overrides, page),
          url: url_for(response),
          description: description_for(response, overrides, page),
          language: resolve_language(response, overrides, page),
          ttl: ttl_for(response, overrides),
          last_build_date: last_build_date_for(response),
          image: overrides[:image] || page.image,
          author: overrides[:author] || feed&.author || page.author,
          categories: feed&.categories || [],
          explicit: feed&.explicit,
          icon: page.icon
        )
      end

      ##
      # The language of a page: the config override, else the +Content-Language+ header, else the document
      # root's +lang+, +og:locale+ or JSON-LD +inLanguage+ ({PageMetadata#language}). The one resolution of the
      # page language; {Vocabulary.[]} scopes the heuristics by it. A header's primary tag must be exactly two
      # letters (+en-US+ is +en+, +de, en+ is +de+; +jav+ is not +ja+).
      #
      # @param response [Html2rss::RequestService::Response]
      # @param overrides [Hash{Symbol => Object}] optional channel overrides (+:language+)
      # @return [String, nil]
      def language_for(response, overrides = NO_OVERRIDES)
        resolve_language(response, overrides, PageMetadata.new(response))
      end

      private

      def resolve_language(response, overrides, page)
        overrides[:language] || header_language(response) || page.language
      end

      # The header's primary tag, lowercased; the header name and tag are case-insensitive (BCP 47).
      def header_language(response)
        response.header('content-language').to_s.downcase(:ascii)[/\A[a-z]{2}(?![a-z])/]
      end

      def url_for(response) = Html2rss::Url.from_absolute(response.url)

      def title_for(response, overrides, page) = overrides[:title] || page.title || url_for(response).channel_titleized

      def description_for(response, overrides, page)
        return overrides[:description] unless overrides[:description].to_s.empty?

        page.description || format(DEFAULT_DESCRIPTION_TEMPLATE, url: url_for(response))
      end

      def ttl_for(response, overrides)
        return overrides[:ttl].to_i if overrides[:ttl]

        max_age = response.headers['cache-control']&.match(/max-age=(\d+)/)&.[](1)
        max_age ? max_age.to_i.fdiv(60).ceil : DEFAULT_TTL_MINUTES
      end

      def last_build_date_for(response)
        header = response.headers['last-modified']
        return Time.now unless header

        Time.httpdate(header)
      rescue ArgumentError
        Time.now
      end
    end

    ##
    # @param title [String]
    # @param url [Html2rss::Url, String]
    # @param description [String]
    # @param language [String, nil]
    # @param ttl [Integer]
    # @param last_build_date [Time, String]
    # @param image [Html2rss::Url, String, nil]
    # @param author [String, nil]
    # @param categories [Array<Array<String>>] each category followed by its subcategories
    # @param explicit [Boolean, nil]
    # @param icon [Html2rss::Url, String, nil]
    # rubocop:disable-next Metrics/ParameterLists, Metrics/MethodLength -- Data.define members are the channel contract
    def initialize(title:, url:, description:, language:, ttl:, last_build_date:, image:, author:,
                   categories: [], explicit: nil, icon: nil)
      super(
        title: freeze_string(title),
        url: url.is_a?(Url) ? url : Url.from_absolute(url),
        description: freeze_string(description),
        language: language && freeze_string(language),
        ttl: Integer(ttl),
        last_build_date: normalize_last_build_date(last_build_date),
        image: normalize_image(image),
        author: author && freeze_string(author),
        categories: categories.map { |path| path.map { freeze_string(_1) }.freeze }.freeze,
        explicit:,
        icon: normalize_image(icon)
      )
    end

    private

    def marshal_dump
      [title, url, description, language, ttl, last_build_date, image, author, categories, explicit, icon]
    end

    def marshal_load((title, url, description, language, ttl, last_build_date, image, author, categories, explicit,
                      icon))
      initialize(title:, url:, description:, language:, ttl:, last_build_date:, image:, author:, categories:,
                 explicit:, icon:)
    end

    def freeze_string(value) = value.to_s.dup.freeze

    def normalize_image(value)
      return value if value.is_a?(Url)
      return if value.nil?

      Url.sanitize(value.to_s)
    end

    def normalize_last_build_date(value)
      return value if value.is_a?(Time)
      raise InvalidOption, 'last_build_date must be a Time or HTTP-date String' unless value.is_a?(String)

      Time.httpdate(value)
    end
  end
end
