# frozen_string_literal: true

module Html2rss
  class AutoSource
    module ArticleRules
      ##
      # The image of a card: which node carries it and in which order (srcset, +img+ source, CSS background, video
      # poster). What a fetchable image URL is belongs to {Html::ImageSource}.
      module Image
        # Optional quoting around a CSS `url(...)` value.
        QUOTES = ['"', "'"].freeze
        # Nodes whose +srcset+ is an image source.
        SRCSET_NODES = Set[:img, :source, :picture].freeze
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
          def from_card(root) = srcset_image(root) || from_nodes(root)

          ##
          # The one owner of which nodes carry a card image; {AutoSource::ArticleExtractor} reads its image from
          # these and the segmenter reads them to tell a card's own image from a neighbour's.
          #
          # @param node [Html::SST::Node]
          # @return [String, nil] the node's +img+ source ({Html::ImageSource.lazy_src}) when fetchable and its
          #   declared size is plausible ({plausible_size?}); for a lazy source a single-pixel size is no judgment,
          #   as it describes the placeholder, but the aspect-ratio bound still applies
          def src_of(node)
            return unless node.image?

            src = node.attrs.src
            url = Html::ImageSource.lazy_src(node.attrs.raw, src)
            url if plausible_size?(node, single_pixel: url == src)
          end

          # @param node [Html::SST::Node]
          # @return [String, nil] the +poster+ of a +video+ when fetchable
          def poster_of(node)
            poster = node.attrs.raw['poster'] if node.name == :video
            poster if Html::ImageSource.remote_src?(poster)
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
              .select { |src| Html::ImageSource.remote_src?(src) }
              .max_by(&:size)
          end

          private

          # One walk of the card gathers the +img+ source, the style urls and the poster; the priority is applied
          # after it.
          def from_nodes(root)
            src = poster = nil
            styles = []
            root.each_node do |node|
              src ||= src_of(node)
              poster ||= poster_of(node)
              (style = style_of(node)) && (styles << style)
            end
            src || best_from_styles(styles) || poster
          end

          def srcset_image(root)
            nodes = root.find_all { |n| SRCSET_NODES.include?(n.name) && (n.name != :img || plausible_size?(n)) }
            Html::ImageSource.best_from_srcsets(nodes.map { |n| n.attrs.srcset })
          end

          # @return [Array<Integer>, nil] width and height when the node declares both as positive numbers
          def declared_size(node)
            width = dimension(node.attrs.raw['width'])
            height = dimension(node.attrs.raw['height'])
            [width, height] if width&.positive? && height&.positive?
          end

          # An absent or non-decimal dimension (+auto+, +50%+) is nil; a +px+ suffix is ignored.
          def dimension(value)
            number = value.to_s.strip.delete_suffix('px')
            Integer(number, 10, exception: false) if number.length <= MAX_DIMENSION_DIGITS
          end

          def style_url(style)
            s = style.to_s
            return if s.length > Html::ImageSource::MAX_ATTR_CHARS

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
