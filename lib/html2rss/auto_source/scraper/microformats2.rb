# frozen_string_literal: true

require 'nokogiri'

module Html2rss
  class AutoSource
    module Scraper
      ##
      # Scrapes h-entry objects based on Microformats2 specifications.
      #
      # @see https://microformats.org/wiki/h-entry
      class Microformats2 < Base
        # Selector for Microformats2 h-entry containers.
        ENTRY_SELECTOR = '.h-entry, [class*="h-entry"]'

        # @return [Symbol] scraper config key
        def self.options_key = :microformats2

        ##
        # @param _opts [Hash] unused options
        # @return [Integer]
        def self.request_slots(_opts = {}) = 0

        class << self
          # @param parsed_body [Nokogiri::HTML5::Document, nil] parsed HTML document
          # @return [Boolean] whether Microformats2 h-entry elements exist
          def articles?(parsed_body)
            return false unless parsed_body

            !parsed_body.at_css(ENTRY_SELECTOR).nil?
          end
        end

        # @param parsed_body [Nokogiri::HTML5::Document] parsed HTML document
        # @param url [String, Html2rss::Url] base page URL
        # @return [void]
        def initialize(parsed_body, url:)
          super(parsed_body, url: Html2rss::Url.from_absolute(url))
        end

        ##
        # Yields normalized article hashes extracted from h-entry elements.
        #
        # @yieldparam article [Hash{Symbol => Object}] normalized article hash
        # @return [Enumerator, void] enumerator when no block is given
        def each
          return enum_for(:each) unless block_given?

          parsed_body.css(ENTRY_SELECTOR).each do |entry|
            article = build_article(entry)
            yield article if article
          end
        end

        private

        # @param entry [Nokogiri::XML::Element] entry DOM node
        # @return [Hash{Symbol => Object}, nil] article hash or nil
        def build_article(entry)
          title = extract_title(entry)
          article_url = extract_url(entry)
          return unless title || article_url

          assemble_article(entry, title, article_url)
        end

        # @param entry [Nokogiri::XML::Element] entry DOM node
        # @return [String, nil] title text
        def extract_title(entry)
          node = entry.at_css('.p-name')
          text = node&.text&.strip
          text unless text.to_s.empty?
        end

        # @param entry [Nokogiri::XML::Element] entry DOM node
        # @return [Html2rss::Url, nil] resolved article URL
        def extract_url(entry)
          node = entry.at_css('.u-url')
          raw_url = node&.attr('href')&.strip
          resolve_url(raw_url)
        end

        # @param entry [Nokogiri::XML::Element] entry DOM node
        # @param title [String, nil] article title
        # @param article_url [Html2rss::Url, nil] resolved article URL
        # @return [Hash{Symbol => Object}] assembled article hash
        def assemble_article(entry, title, article_url)
          { title:, url: article_url || url, description: extract_description(entry),
            image: extract_image(entry), author: extract_author(entry),
            published_at: extract_published_at(entry), categories: extract_categories(entry) }.compact
        end

        # @param entry [Nokogiri::XML::Element] entry DOM node
        # @return [String, nil] description text or html
        def extract_description(entry)
          node = entry.at_css('.e-content, .p-summary')
          content = node&.inner_html&.strip || node&.text&.strip
          content unless content.to_s.empty?
        end

        # @param entry [Nokogiri::XML::Element] entry DOM node
        # @return [String, nil] image URL
        def extract_image(entry)
          node = entry.css('.u-featured, .u-photo').find { !author_node?(_1, entry) }
          raw_src = node&.attr('src')&.strip || node&.attr('href')&.strip
          resolve_url(raw_src)&.to_s
        end

        # @param node [Nokogiri::XML::Element] candidate node
        # @param entry [Nokogiri::XML::Element] entry DOM node
        # @return [Boolean] whether the node is, or sits inside, an author card within the entry
        def author_node?(node, entry)
          chain = [node, *node.ancestors.take_while { _1 != entry }]
          chain.any? { _1['class'].to_s.split.intersect?(%w[p-author h-card]) }
        end

        # @param entry [Nokogiri::XML::Element] entry DOM node
        # @return [String, nil] author text
        def extract_author(entry)
          node = entry.at_css('.p-author .p-name, .p-author, .h-card .p-name')
          text = node&.text&.strip
          text unless text.to_s.empty?
        end

        # @param entry [Nokogiri::XML::Element] entry DOM node
        # @return [String, nil] published timestamp
        def extract_published_at(entry)
          node = entry.at_css('.dt-published')
          timestamp = (node && datetime_reading(node))&.strip
          timestamp unless timestamp.to_s.empty?
        end

        # @param node [Nokogiri::XML::Element] +.dt-published+ node
        # @return [String, nil] the +datetime+ of a +time+, +ins+ or +del+ when it is a valid date, else the text
        def datetime_reading(node)
          attribute = node.attr('datetime')
          return attribute&.strip || node.text unless attribute && Html2rss::Html::DatetimeValue.applies_to?(node)

          Html2rss::Html::DatetimeValue.reading(attribute, node.text)
        end

        # @param entry [Nokogiri::XML::Element] entry DOM node
        # @return [Array<String>, nil] categories array
        def extract_categories(entry)
          categories = entry.css('.p-category').map { _1.text.strip }.reject(&:empty?)
          categories unless categories.empty?
        end

        # @param raw_url [String, nil] raw URL string
        # @return [Html2rss::Url, nil] resolved absolute URL or nil
        def resolve_url(raw_url)
          return if raw_url.to_s.empty?

          Html2rss::Url.from_relative(raw_url, url)
        rescue Html2rss::InvalidUrl
          nil
        end
      end
    end
  end
end
