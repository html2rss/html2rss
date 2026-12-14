# frozen_string_literal: true

require 'strscan'

module Html2rss
  class RequestService
    module Charset
      ##
      # The HTML "prescan a byte stream to determine its encoding" algorithm over the first 1024 bytes: comments
      # are skipped, only +<meta>+ tags count (a +charset+ attribute, or +content+ with
      # +http-equiv="content-type"+), and the first label that resolves wins. A meta tag whose +>+ lies past the
      # window is ignored. UTF-16 labels mean UTF-8 and x-user-defined means windows-1252.
      class MetaPrescan
        # Bytes the prescan reads.
        WINDOW = 1024
        # ASCII whitespace as the prescan defines it.
        SPACE = /[\t\n\f\r ]*/
        # A +charset=+ label inside a meta +content+ value: double-quoted, single-quoted or bare.
        CONTENT_CHARSET = /charset[\t\n\f\r ]*=[\t\n\f\r ]*(?:"([^"]*)"|'([^']*)'|([^\t\n\f\r ;"'][^\t\n\f\r ;]*))?/
        # Encodings a meta label may not select, and what the document uses instead.
        META_OVERRIDES = { 'UTF-16BE' => 'utf-8', 'UTF-16LE' => 'utf-8', 'x-user-defined' => 'windows-1252' }.freeze
        # A +charset+ attribute whose label does not resolve: unlike no label at all, it stops a later +content+
        # declaration from setting one, and the meta tag is skipped.
        FAILURE = :failure
        private_constant :WINDOW, :SPACE, :CONTENT_CHARSET, :META_OVERRIDES, :FAILURE

        ##
        # @param bytes [String] binary response body
        # @return [String, nil] the normalized label of the first meta declaration that resolves
        def self.call(bytes) = new(bytes.byteslice(0, WINDOW)).label

        # @param bytes [String] binary prescan window
        def initialize(bytes)
          @scanner = StringScanner.new(bytes)
        end

        # @return [String, nil] the normalized label of the first meta declaration that resolves
        def label
          until @scanner.eos?
            found = step
            return found if found
          end
        end

        private

        def step
          return meta_label(attributes) if @scanner.skip(%r{<meta[\t\n\f\r /]}i)

          skip_markup
          nil
        end

        def skip_markup
          if @scanner.peek(4) == '<!--' then skip_comment
          elsif @scanner.skip(%r{</?[a-z][^\t\n\f\r >]*}i) then attributes
          elsif @scanner.skip(%r{<[!/?]}) then @scanner.skip_until(/>/)
          else @scanner.skip(/<?[^<]*/)
          end
        end

        # The prescan ends a comment at the first "-->" after "<!" (so "<!-->" is a whole comment), never at "--!>".
        def skip_comment
          close = @scanner.string.index('-->', @scanner.pos)
          close ? @scanner.pos = close + 3 : @scanner.terminate
        end

        def attributes
          found = {}
          while (name, value = attribute)
            found[name] = value unless found.key?(name)
          end
          found unless @scanner.eos?
        end

        def attribute
          @scanner.skip(%r{[\t\n\f\r /]*})
          return if @scanner.eos? || @scanner.check(/>/)

          name = @scanner.scan(%r{=?[^\t\n\f\r />=]*}).downcase
          @scanner.skip(SPACE)
          return [name, ''] unless @scanner.skip(/=/)

          @scanner.skip(SPACE)
          [name, attribute_value.downcase]
        end

        def attribute_value
          case @scanner.scan(/["']/)
          when '"' then @scanner.scan(/[^"]*/).tap { @scanner.skip(/"/) }
          when "'" then @scanner.scan(/[^']*/).tap { @scanner.skip(/'/) }
          else @scanner.scan(/[^\t\n\f\r >]*/)
          end
        end

        def meta_label(attributes)
          return unless attributes

          label, need_pragma = declared_label(attributes)
          return if label == FAILURE || (need_pragma && attributes['http-equiv'] != 'content-type')

          META_OVERRIDES.fetch(Labels[label], label)
        end

        def declared_label(attributes)
          attributes.reduce([nil, nil]) do |(label, need_pragma), (name, value)|
            case name
            when 'charset' then [resolvable(value) || FAILURE, false]
            when 'content' then label.nil? && (found = content_label(value)) ? [found, true] : [label, need_pragma]
            else [label, need_pragma]
            end
          end
        end

        def content_label(value)
          match = value.match(CONTENT_CHARSET) or return

          resolvable(match.captures.compact.first)
        end

        def resolvable(value)
          label = Labels.normalize(value)
          label if Labels[label]
        end
      end
    end
  end
end
