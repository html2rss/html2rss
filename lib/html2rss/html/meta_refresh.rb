# frozen_string_literal: true

require 'strscan'

module Html2rss
  module Html
    ##
    # The one owner of a declarative refresh value (+<meta http-equiv="refresh" content="...">+), following the
    # HTML Standard's "shared declarative refresh steps": an optional delay of digits (a fraction after it is
    # ignored), then optional whitespace and one +;+ or +,+, then an optional +url=+ (quotes allowed) and the
    # target. A value the steps reject is no refresh. Nothing is fetched and no delay is waited for.
    module MetaRefresh
      # ASCII whitespace of the HTML spec: space, tab, LF, FF, CR.
      SPACE = /[ \t\n\f\r]*/
      private_constant :SPACE

      # A valid refresh: the delay in whole seconds and the target as written (unresolved), nil when the value
      # names none (the page refreshes itself).
      Refresh = Data.define(:delay, :url)

      class << self
        ##
        # @param content [String, nil] the +content+ attribute of a refresh +<meta>+
        # @return [Refresh, nil] the refresh, nil when the steps reject the value
        def parse(content)
          scanner = StringScanner.new(content.to_s)
          scanner.skip(SPACE)
          delay = scanner.scan(/\d*/)
          return if delay.empty? && scanner.peek(1) != '.'

          scanner.skip(/[\d.]*/)
          return unless scanner.eos? || separated?(scanner)

          Refresh.new(delay: delay.to_i, url: (url_string(scanner) unless scanner.eos?))
        end

        ##
        # The first refresh in a document that names a target.
        #
        # @param doc [Nokogiri::XML::Node] parsed HTML document
        # @return [String, nil] the target as written, unresolved
        def target_in(doc)
          doc.css('meta[http-equiv][content]').each do |node|
            next unless node['http-equiv'].strip.casecmp?('refresh')

            target = parse(node['content'])&.url
            return target if target
          end
          nil
        end

        private

        # After the delay only whitespace or one +;+ / +,+ may come before the target.
        def separated?(scanner)
          return false unless scanner.match?(/[;, \t\n\f\r]/)

          scanner.skip(SPACE)
          scanner.skip(/[;,]/)
          scanner.skip(SPACE)
          true
        end

        # The target after an optional +url=+ and opening quote, cut at the closing quote; nil when empty.
        def url_string(scanner)
          return present(scanner.rest) if scanner.match?(/u/i) && !scanner.skip(/url#{SPACE.source}=#{SPACE.source}/i)

          quote = scanner.scan(/['"]/)
          string = scanner.rest
          present(quote ? string.split(quote, 2).first : string)
        end

        def present(string)
          string = string.to_s.strip
          string unless string.empty?
        end
      end
    end
  end
end
