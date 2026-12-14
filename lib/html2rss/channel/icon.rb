# frozen_string_literal: true

module Html2rss
  class Channel
    ##
    # Picks a page's best icon from its +link+ tags by score alone, without downloading any of them:
    # +rel=icon+ 1000, +shortcut icon+ 900, +apple-touch-icon+ 850; SVG +100, PNG +50, ICO +25;
    # +sizes=any+ +50, else +min(log2(px), 12)+ for the largest stated size. Ties keep document order.
    # +mask-icon+ never counts, and a page without icon links has none: +/favicon.ico+ is never guessed.
    module Icon
      # Score by the rel that names the icon.
      APPLE_TOUCH_RELS = %w[apple-touch-icon apple-touch-icon-precomposed].to_set.freeze
      # Score by the icon's format.
      FORMAT_SCORES = { 'svg' => 100, 'png' => 50, 'ico' => 25 }.freeze
      # Formats named by a +type+ attribute.
      TYPE_FORMATS = {
        'image/svg+xml' => 'svg', 'image/png' => 'png', 'image/x-icon' => 'ico', 'image/vnd.microsoft.icon' => 'ico'
      }.freeze
      # Score for a scalable icon (+sizes=any+).
      ANY_SIZE_SCORE = 50
      # Ceiling of the size score (a 4096px icon).
      MAX_SIZE_SCORE = 12
      private_constant :APPLE_TOUCH_RELS, :FORMAT_SCORES, :TYPE_FORMATS, :ANY_SIZE_SCORE, :MAX_SIZE_SCORE

      class << self
        ##
        # @param document [Nokogiri::HTML::Document]
        # @param base_url [Html2rss::Url, String, nil] the page base the +href+ resolves against
        # @return [Html2rss::Url, nil] the highest-scored http(s) icon
        def best(document, base_url)
          document.css('link[rel][href]').filter_map do |link|
            next unless (rel = rel_score(link['rel'])) && (url = Url.resolve_web(link['href'], base_url))

            [rel + format_score(link['type'], url) + size_score(link['sizes']), url]
          end.max_by(&:first)&.last
        end

        private

        def rel_score(rel)
          tokens = rel.downcase.split
          return 850 if tokens.any? { |token| APPLE_TOUCH_RELS.include?(token) }
          return unless tokens.include?('icon')

          tokens.include?('shortcut') ? 900 : 1000
        end

        def format_score(type, url)
          format = TYPE_FORMATS[type.to_s.strip.downcase] || File.extname(url.path.to_s).delete_prefix('.').downcase
          FORMAT_SCORES.fetch(format, 0)
        end

        def size_score(sizes)
          tokens = sizes.to_s.downcase.split
          return ANY_SIZE_SCORE if tokens.include?('any')

          pixels = tokens.filter_map { |size| size.split('x').map(&:to_i).max }.max.to_i
          pixels.positive? ? [Math.log2(pixels), MAX_SIZE_SCORE].min : 0
        end
      end
    end
  end
end
