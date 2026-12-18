# frozen_string_literal: true

module Html2rss
  module Html
    ##
    # The one vocabulary of elements a sighted reader does not see, in two kinds:
    #
    # - unrendered: a +hidden+ attribute, an inline +display: none+ or +content-visibility: hidden+, or a hiding
    #   utility class ({HIDDEN_CLASSES}). Neither seen nor spoken.
    # - screen-reader-only: an off-screen or visually-hidden class ({SCREEN_READER_CLASS}: +sr-only+,
    #   +visually-hidden+, +h-offscreen+, +_screen-reader-only+, +screen-reader-text+, ...) or the same
    #   technique inline ({.visually_hidden_style?}: positioned far off screen, a font of 1px or less on a leaf, a clip
    #   with no area). Spoken, not seen.
    #
    # Titles keep what is seen, so screen-reader-only text leaves a title when other words remain
    # ({Html2rss::AutoSource::ArticleExtractor::TitlePieces}) and stays when it holds the only words.
    # Only the element's own inline +style+ is read; no stylesheet or cascade is evaluated, so every inline rule
    # is narrow: an ambiguous value (+font-size: 0+, which also collapses inline-block gaps around children that
    # set their own size; +text-indent+; a clip on a static element) is left visible.
    #
    # +aria-hidden="true"+ is neither: the element is seen, only not spoken. Callers pick the kind they
    # need: a sponsorship label still counts when spoken ({AutoSource::LinkDestination::Sponsorship}), while titles
    # and item anchors keep only what is seen ({.concealed?}). Inputs are plain attribute values, so
    # SST and Nokogiri callers share it.
    module Visibility
      # Inline style that hides an element.
      HIDDEN_STYLE = /(?:display\s*:\s*none|content-visibility\s*:\s*hidden)/i
      # Utility class tokens that keep an element from rendering.
      HIDDEN_CLASSES = Set['hidden', 'd-none', 'is-hidden', 'hide'].freeze
      # A responsive display utility (Bootstrap +d-md-block+, Tailwind +md:flex+): the element renders from that
      # breakpoint up, so a hiding class beside it hides it only below, and a sighted reader on a wide screen sees it.
      RESPONSIVE_DISPLAY = /
        \A(?:d-(?:sm|md|lg|xl|xxl)-(?:block|inline|inline-block|flex|inline-flex|grid|inline-grid|table|
                                       table-cell|table-row|contents)|
           (?:sm|md|lg|xl|2xl):(?:block|inline|inline-block|flex|inline-flex|grid|inline-grid|table|table-cell|
                                  table-row|contents|list-item|flow-root))\z
      /x
      # Off-screen / visually-hidden class token, with an optional utility or BEM prefix (+u-+, +h-+,
      # +card__+, a leading +_+) and a +-focusable+ variant that shows only on keyboard focus.
      SCREEN_READER_CLASS = /
        \A_?(?:[a-z0-9]+(?:-|__))?
        (?:sr[-_]only|visually-?hidden|screen-?reader-(?:only|text)|off-?screen|element-invisible|
           assistive-text|show-for-sr|ui-helper-hidden-accessible)
        (?:-focusable)?\z
      /ix
      # An off-screen position, as in the classic +position: absolute; left: -9999px+ (the threshold of
      # dom_smoothie +strict_visibility+, MIT). Static elements ignore offsets, so they never match.
      OFFSCREEN_LIMIT_PX = -999
      # +right+ and +bottom+ offsets push into scrollable area, so only +left+ and +top+ count.
      OFFSET_PROPERTIES = %w[left top].freeze
      # Offsets and clips apply to out-of-flow elements. A relative element only shifts in place (a carousel slide at
      # +left: -2000px+ is scrolled, not hidden).
      CLIPPED_POSITIONS = Set['absolute', 'fixed'].freeze
      # Text this small is read by nobody (dom_smoothie +strict_visibility+: a font of 1px or less).
      TINY_FONT_PX = 1
      # +clip-path: inset(50%)+ and +inset(100%)+ leave no area at all.
      EMPTY_CLIP_PATH = /\Ainset\(\s*(?:50|100)%\s*\)\z/
      # Properties the inline rules read; a style naming none of them is not parsed.
      STYLE_PROPERTIES = /left|top|font-size|clip/i
      LENGTH = /\A(?:(-?(?:\d+(?:\.\d*)?|\.\d+))px|0+)\z/
      private_constant :RESPONSIVE_DISPLAY, :OFFSCREEN_LIMIT_PX, :OFFSET_PROPERTIES, :CLIPPED_POSITIONS, :TINY_FONT_PX,
                       :EMPTY_CLIP_PATH, :LENGTH, :STYLE_PROPERTIES

      class << self
        ##
        # @param class_names [Array<String>] class tokens
        # @param style [String, nil] inline style
        # @param hidden [Boolean] whether the element carries a +hidden+ attribute
        # @return [Boolean] whether the element is not rendered at all
        def unrendered?(class_names, style:, hidden:)
          hidden || style.to_s.match?(HIDDEN_STYLE) || hiding_class?(class_names)
        end

        ##
        # @param class_names [Array<String>] class tokens
        # @param style [String, nil] inline style
        # @param leaf [Boolean] whether the element has no element children (see {.visually_hidden_style?})
        # @return [Boolean] whether a class or the inline style keeps the element off screen for screen readers only
        def screen_reader_only?(class_names, style: nil, leaf: false)
          class_names.any? { _1.match?(SCREEN_READER_CLASS) } || visually_hidden_style?(style, leaf:)
        end

        ##
        # @param style [String, nil] inline style
        # @param leaf [Boolean] whether the element has no element children: a container with a tiny font is a
        #   spacer hack whose children set their own size, so the font rule reads leaves only
        # @return [Boolean] whether the style positions an absolute or fixed element far off screen, sets a font of
        #   1px or less on a leaf, or clips it to nothing; +font-size: 0+ and a clip on a static element do not count
        def visually_hidden_style?(style, leaf: false)
          return false unless style&.match?(STYLE_PROPERTIES)

          rules = declarations(style)
          offscreen?(rules) || (leaf && tiny_font?(rules)) || empty_clip?(rules)
        end

        ##
        # @param class_names [Array<String>] class tokens
        # @param style [String, nil] inline style
        # @param hidden [Boolean] whether the element carries a +hidden+ attribute
        # @param leaf [Boolean] whether the element has no element children (see {.visually_hidden_style?})
        # @return [Boolean] whether a sighted reader does not see the element
        def concealed?(class_names, style:, hidden:, leaf: false)
          unrendered?(class_names, style:, hidden:) || screen_reader_only?(class_names, style:, leaf:)
        end

        private

        # A hiding class counts unless a responsive display utility also shows the element at some breakpoint.
        def hiding_class?(class_names)
          class_names.any? { HIDDEN_CLASSES.include?(_1) } && class_names.none? { _1.match?(RESPONSIVE_DISPLAY) }
        end

        # Last declaration of a property wins, as in CSS. +!important+ is accepted as written (stripped, the value
        # applies) and an invalid value is read as is: it matches no length, so no rule fires on it.
        def declarations(style)
          style.split(';').each_with_object({}) do |rule, rules|
            name, _, value = rule.partition(':')
            rules[name.strip.downcase] = value.sub(/!\s*important\s*\z/i, '').strip.downcase
          end
        end

        def offscreen?(rules)
          CLIPPED_POSITIONS.include?(rules['position']) &&
            OFFSET_PROPERTIES.any? { (length = pixels(rules[_1])) && length <= OFFSCREEN_LIMIT_PX }
        end

        def tiny_font?(rules)
          size = pixels(rules['font-size'])
          !size.nil? && size.positive? && size <= TINY_FONT_PX
        end

        def empty_clip?(rules)
          rules['clip-path']&.match?(EMPTY_CLIP_PATH) || empty_rect?(rules)
        end

        # +clip: rect(top, right, bottom, left)+ on a positioned element that has no height or no width.
        def empty_rect?(rules)
          lengths = rect_lengths(rules)
          return false unless lengths.size == 4 && lengths.none?(&:nil?)

          top, right, bottom, left = lengths
          top == bottom || left == right
        end

        # @return [Array<Float, nil>] the sides of a +clip+ on an absolutely positioned element, +nil+ for one that
        #   is no px length (+auto+)
        def rect_lengths(rules)
          return [] unless CLIPPED_POSITIONS.include?(rules['position'])

          rules['clip'].to_s[/\Arect\(([^)]+)\)\z/, 1].to_s.scan(/[^\s,]+/).map { pixels(_1) }
        end

        # @return [Float, nil] a px length or a bare zero (CSS accepts no other unitless length)
        def pixels(value) = (match = LENGTH.match(value)) && Float(match[1] || 0)
      end
    end
  end
end
