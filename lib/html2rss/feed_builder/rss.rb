# frozen_string_literal: true

require 'rss'

module Html2rss
  module FeedBuilder
    ##
    # Builds an RSS Feed by providing channel, articles and stylesheets.
    #
    # A media feed ({ItemPresentation.media_feed?}) also gets the podcast tags clients play from:
    # channel +itunes:image+, +itunes:author+, +itunes:category+ (nesting its subcategories) and
    # +itunes:explicit+ (+true+ or +false+), item +itunes:duration+ (+HH:MM:SS+) and +itunes:image+, each
    # only when known; categories and the explicit flag only when the followed native feed states them.
    #
    # +managingEditor+ carries the channel author only when it is an RSS 2.0 email address
    # (+editor@example.com+ or +editor@example.com (Name)+); a plain name is no managing editor.
    # An item author follows the same rule: an email address is +author+, any other name is +dc:creator+.
    class Rss # rubocop:disable Metrics/ClassLength -- channel, item and podcast projections stay co-located
      # First duration in seconds that +itunes:duration+ cannot spell as +HH:MM:SS+ (100 hours).
      MAX_CLOCK_DURATION = 100 * 3600
      # An RSS 2.0 person: an email address, optionally followed by the name in parentheses.
      EMAIL_PERSON = /\A[^\s@()]+@[^\s@()]+(?: \(.+\))?\z/

      # Characters outside the XML 1.0 +Char+ production (control characters, U+FFFE, U+FFFF). One of them makes
      # a strict feed reader reject the whole feed, so every text written into the maker passes {.xml_text}.
      XML_ILLEGAL = /[^\u0009\u000A\u000D\u0020-\uD7FF\uE000-\uFFFD\u{10000}-\u{10FFFF}]/
      # Unicode tag characters (U+E0000 to U+E007F) are legal XML and invisible: they carry hidden instructions
      # ("ASCII smuggling"). Group 1 keeps the emoji tag sequences of the England, Scotland and Wales flags, which
      # are real content; a black flag followed by any other tags is stripped.
      TAG_CHARACTERS = /(\u{1F3F4}(?:\u{E0067}\u{E0062}(?:\u{E0065}\u{E006E}\u{E0067}|\u{E0073}\u{E0063}\u{E0074}|
        \u{E0077}\u{E006C}\u{E0073})\u{E007F}))|[\u{E0000}-\u{E007F}]/x
      private_constant :XML_ILLEGAL, :TAG_CHARACTERS

      class << self
        # @param value [Object] a value about to be written into the maker
        # @return [Object] +value+ without XML-illegal characters and Unicode tag characters when it is a String;
        #   anything else unchanged
        def xml_text(value) = value.is_a?(String) ? value.gsub(XML_ILLEGAL, '').gsub(TAG_CHARACTERS, '\\1') : value

        # @param article [Html2rss::Article] source article
        # @param item_maker [RSS::Maker::RSS20::ItemsBase::ItemBase] RSS item builder
        # @return [void]
        def add_item(article, item_maker)
          add_item_string_values(article, item_maker)
          add_item_categories(article, item_maker)
          add_enclosure(ItemPresentation.rss_enclosure_for(article), item_maker)
          add_item_guid(article, item_maker)
        end

        # @param enclosure [Html2rss::Article::Enclosure, nil] built enclosure object for the current RSS item
        # @param maker [RSS::Maker::RSS20::ItemsBase::ItemBase] RSS item builder
        # @return [void]
        def add_enclosure(enclosure, maker)
          return unless enclosure

          maker.enclosure.tap do |enclosure_maker|
            enclosure_maker.url = xml_text(enclosure.url.to_s)
            enclosure_maker.type = xml_text(enclosure.type)
            enclosure_maker.length = enclosure.bytes_length
          end
        end

        private

        def add_item_string_values(article, item_maker)
          item_maker.title = xml_text(article.title)
          add_item_author(xml_text(article.author), item_maker)
          add_item_description(article, item_maker)
          item_maker.link = article.url.to_s if article.url
          item_maker.pubDate = article.published_at&.rfc2822
        end

        def add_item_description(article, item_maker)
          description = ItemPresentation.description_for(article)
          item_maker.description = xml_text(description) if description
        end

        # RSS 2.0 +author+ must be an email address; any other name goes to +dc:creator+.
        def add_item_author(author, item_maker)
          if EMAIL_PERSON.match?(author)
            item_maker.author = author
          else
            item_maker.dc_creator = author
          end
        end

        def add_item_categories(article, item_maker)
          article.categories.each { |category| item_maker.categories.new_category.content = xml_text(category) }
        end

        def add_item_guid(article, item_maker)
          item_maker.guid.tap do |guid|
            guid.content = xml_text(article.guid)
            guid.isPermaLink = false
          end
        end
      end

      ##
      # @param channel [Html2rss::Channel] The channel information for the RSS feed.
      # @param articles [Array<Html2rss::Article>] The articles to include; those with nothing to show
      #   ({ItemPresentation.renderable?}) are left out.
      # @param stylesheets [Array<Hash>] An optional array of stylesheet configurations.
      # @param generator [String] required preformatted generator comment (from {Status})
      def initialize(channel:, articles:, generator:, stylesheets: [])
        raise InvalidOption, 'generator must be a non-blank String' if StringUtil.blank?(generator)

        @channel = channel
        @articles = articles.select { |article| ItemPresentation.renderable?(article) }
        @stylesheets = stylesheets
        @generator = generator
        @media_feed = ItemPresentation.media_feed?(@articles)
      end

      # @return [RSS::Rss] RSS 2.0 document instance
      def call
        RSS::Maker.make('2.0') do |maker|
          Stylesheet.add(maker, stylesheets)

          make_channel(maker)
          make_items(maker)
        end
      end

      private

      attr_reader :channel, :articles, :generator, :media_feed

      def xml(value) = self.class.xml_text(value)

      def stylesheets
        @stylesheets.map { |style| Stylesheet.new(**style) }
      end

      # rubocop:disable-next Metrics/AbcSize, Metrics/MethodLength
      def make_channel(maker)
        channel_maker = maker.channel
        channel_maker.language = xml(channel.language)
        channel_maker.title = xml(channel.title)
        channel_maker.description = xml(channel.description)
        channel_maker.ttl = channel.ttl

        channel_maker.managingEditor = xml(channel.author) if EMAIL_PERSON.match?(channel.author)
        channel_maker.link = xml(channel.url.to_s)
        channel_maker.generator = xml(generator)
        channel_maker.updated = channel.last_build_date

        make_image(maker.image) if channel.image || channel.icon
        make_podcast_channel(channel_maker) if media_feed
      end

      def make_podcast_channel(channel_maker)
        channel_maker.itunes_image = xml(channel.image)
        channel_maker.itunes_author = xml(channel.author)
        channel_maker.itunes_explicit = channel.explicit&.to_s
        channel.categories.each { add_itunes_category(channel_maker, *_1) }
      end

      def add_itunes_category(channel_maker, name, *subcategories)
        category = channel_maker.new_itunes_category(xml(name))
        subcategories.each { category.new_category.text = xml(_1) }
      end

      def make_image(image_maker)
        image_maker.url = xml((channel.image || channel.icon).to_s)
        image_maker.title = xml(channel.title.to_s)
      end

      def make_items(maker)
        articles.each do |article|
          maker.items.new_item do |item_maker|
            self.class.add_item(article, item_maker)
            make_podcast_item(article, item_maker) if media_feed
          end
        end
      end

      def make_podcast_item(article, item_maker)
        duration = ItemPresentation.rss_enclosure_for(article)&.duration
        item_maker.itunes_duration = format_duration(duration) if duration
        item_maker.itunes_image = xml(article.image)
      end

      # +HH:MM:SS+; plain seconds from 100 hours on, which +HH+ cannot spell.
      def format_duration(seconds)
        return seconds.to_s if seconds >= MAX_CLOCK_DURATION

        format('%<hours>02d:%<minutes>02d:%<seconds>02d',
               hours: seconds / 3600, minutes: seconds % 3600 / 60, seconds: seconds % 60)
      end
    end
  end
end
