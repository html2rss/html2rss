# frozen_string_literal: true

require 'cgi'
require 'ipaddr'
require 'nokogiri'
require 'public_suffix'

# Upstream gap (uri-whatwg_parser 0.4.0): requiring the gem replaces the process-wide +URI::DEFAULT_PARSER+ (and
# +URI.parser=+, hence +URI::PARSER+, +URI::Parser+ and the +URI::REGEXP+-style constants) with its parser, and
# prepends +URI::WhatwgParser::Generic+ to +URI::Generic+. Other libraries then see the Standard's rules: HTTPX
# calls +URI.parse("https://:443")+ for +Alt-Svc: h3=":443"+ and the gem raises "host is missing", so fetches
# from CDN-fronted sites fail. This library only needs +URI::WHATWG_PARSER+ inside {Html2rss::Url}, so stdlib's
# +URI::RFC3986_PARSER+ is put back right after the require, even when another gem already loaded the gem first.
#
# The prepended +URI::Generic+ module stays: it defers to stdlib unless the instance was built with a WHATWG
# parser, which only {Html2rss::Url.parse} does. A +URI::Generic+ built with another parser (for example
# +URI::RFC2396_PARSER+) ends up with the default RFC 3986 parser for its later +merge+, +route_from+ and +escape+.
#
# The swap mutates process-wide constants without a lock: require +html2rss+ at boot (eager load), before any
# thread parses a URL. Remove once the gem offers a mode that does not install itself globally, or a
# stdlib-compatible fallback.
require 'uri/whatwg_parser'
# rubocop:disable Html2rss/NoMetaprogramming -- undoing the gem's own constant swap needs remove_const/const_set
URI.send(:remove_const, :DEFAULT_PARSER)
URI.const_set(:DEFAULT_PARSER, URI::RFC3986_PARSER)
# rubocop:enable Html2rss/NoMetaprogramming
URI.parser = URI::RFC3986_PARSER

module Html2rss
  ##
  # A value object representing a resolved, absolute URL with built-in operations.
  # Provides URL resolution, sanitization, and titleization capabilities.
  #
  # @example Creating a URL from a relative path
  #   url = Url.from_relative('/path/to/article', 'https://example.com')
  #   url.to_s # => "https://example.com/path/to/article"
  #
  # @example Sanitizing a raw URL string
  #   url = Url.sanitize('https://example.com/  ')
  #   url.to_s # => "https://example.com/"
  #
  # @example Getting the channel title
  #   url = Url.from_relative('/foo-bar/baz.txt', 'https://example.com')
  #   url.channel_titleized # => "example.com: Foo Bar Baz"
  # rubocop:disable-next Metrics/ClassLength -- value object owns resolve/sanitize/titleize/identity
  class Url
    include Comparable

    # Closed set of query params that carry campaign or referrer data, never page identity.
    # Prefix families (+utm_*+, +at_*+ AT Internet, +itm_*+, +mtm_*+ Matomo, +hsa_*+ HubSpot Ads, +vero_*+) and exact
    # click-id, mailer and campaign keys, after courlan's tracker filters but anchored: bare +source+, +uid+, +cid+
    # stay. +pk_+, +fb_+ and +oly_+ carry real ids too (+pk_id+, +fb_comment_id+), so only
    # their known tracking keys are listed.
    TRACKING_PARAM = /\A(?:(?:utm|at|itm|mtm|hsa|vero)_.*|
      pk_(?:campaign|kwd|keyword|source|medium|content|cid)|
      fb_(?:action_ids|action_types|source|ref)|
      oly_(?:enc_id|anon_id)|
      fbclid|gclid|dclid|gbraid|wbraid|msclkid|twclid|yclid|ysclid|igshid|mc_cid|mc_eid|mkt_tok|
      _hsenc|_hsmi|__hstc|__hssc|__hsfp|xtor|ref|ref_src)\z/ix

    # Redirector wrappers that carry the real target in a query param: Google +/url?q=|url=+ and
    # Facebook +/l.php?u=+. Each rule is [registrable-domain pattern, path, target param names].
    REDIRECTORS = [[/\Agoogle\.[a-z.]+\z/i, '/url', %w[q url]], [/\Afacebook\.com\z/i, '/l.php', %w[u]]].freeze
    private_constant :REDIRECTORS

    # Wrapped redirectors (a Google link to a Facebook link to the page) unwrap at most this deep.
    MAX_UNWRAPS = 5
    private_constant :MAX_UNWRAPS

    # PublicSuffix's own default reads its bundled list with Encoding.default_external,
    # which is US-ASCII when MCP hosts or cron spawn Ruby without a locale.
    PUBLIC_SUFFIX_LIST = PublicSuffix::List.parse(
      File.read(PublicSuffix::List::DEFAULT_LIST_PATH, encoding: Encoding::UTF_8)
    )

    NO_PARAMS = [].freeze
    private_constant :NO_PARAMS

    # The default set of extra query param names to ignore: none.
    NO_NAMES = Set.new.freeze
    private_constant :NO_NAMES

    # Regular expression for basic URI format validation (RFC 3986 appendix B)
    URI_REGEXP = %r{^(([^:/?#]+):)?(//([^/?#]*))?([^?#]*)(\?([^#]*))?(#(.*))?$}
    # Schemes accepted by channel URL validation.
    SUPPORTED_SCHEMES = %w[http https].to_set.freeze

    ##
    # Creates a URL from a relative reference and base URL, resolved as a browser does (WHATWG URL Standard).
    #
    # @param relative_url [String, Html2rss::Url] the relative URL to resolve
    # @param base_url [String, Html2rss::Url] the base URL to resolve against
    # @return [Url] the resolved, normalized absolute URL
    # @raise [InvalidUrl] if the URL cannot be parsed
    def self.from_relative(relative_url, base_url)
      base = text_of(base_url)
      new(parse(text_of(relative_url), base.empty? ? nil : base))
    rescue URI::Error
      resolve_without_base(relative_url)
    end

    # An absolute reference stays valid when its base is not: the base only matters to a relative one.
    # @param relative_url [String, Html2rss::Url]
    # @return [Url]
    # @raise [InvalidUrl]
    def self.resolve_without_base(relative_url)
      new(parse(text_of(relative_url))).tap { raise InvalidUrl, 'URL must be absolute' unless _1.absolute? }
    rescue URI::Error
      raise InvalidUrl, 'URL could not be parsed'
    end
    private_class_method :resolve_without_base

    # @param value [#to_s] raw URL input
    # @return [String] +value+ as text
    # @raise [URI::InvalidURIError] if the text is not valid in its encoding
    def self.text_of(value)
      value.to_s.tap do |text|
        raise URI::InvalidURIError unless text.valid_encoding?
      end
    end
    private_class_method :text_of

    ##
    # The one parse entry: the WHATWG URL Standard parser, so backslashes, stray colons, percent-encoding,
    # IDNA hosts and relative references behave as in a browser. The parser is shared and thread-safe. It is
    # named explicitly (+URI::WHATWG_PARSER+) because the gem is not the global +URI::DEFAULT_PARSER+ here.
    #
    # Builds a plain +URI::Generic+ from +split+ instead of calling +URI::WHATWG_PARSER.parse+. Upstream gap
    # (uri-whatwg_parser 0.4.0): +parse+ goes through +URI.for+, which picks stdlib scheme classes that apply RFC
    # rules the Standard does not have: +URI::MailTo+ raises on +mailto:addr1?to=jon+ and +URI::LDAP+ drops
    # the +389+ of +ldap://h:389/+. +set_raw_path+ repeats what +parse+ does after +split+, so a non-special URL
    # with an empty first segment keeps its +/.+ (+non-spec:/.//p+). Remove both once +parse+ returns a
    # +URI::Generic+ for such schemes: then this is +URI::WHATWG_PARSER.parse(text, base:)+.
    # +spec/lib/uri/whatwg_parser_contract_spec.rb+ fails when either gap closes or +split+/+path+ change.
    #
    # @param text [String] raw URL or reference
    # @param base [String, nil] absolute URL a relative +text+ resolves against
    # @return [URI::Generic]
    # @raise [URI::Error] if the text does not parse
    def self.parse(text, base = nil)
      URI::Generic.new(*URI::WHATWG_PARSER.split(text, base:), URI::WHATWG_PARSER).tap do |uri|
        uri.set_raw_path(URI::WHATWG_PARSER.path) if uri.scheme # a scheme-less text without base was not parsed by it
      end
    end
    private_class_method :parse

    ##
    # Creates a URL by sanitizing a raw URL string.
    # Removes spaces and extracts the first valid URL from the string, read as a browser does
    # (+http:///a.jpg+ is +http://a.jpg/+).
    #
    # @param raw_url [String] the raw URL string to sanitize
    # @return [Url, nil] the sanitized URL, or nil if no valid URL found
    def self.sanitize(raw_url)
      match = text_of(raw_url).match(%r{(?:https?:[/\\]{2}|ftp://|mailto:)[^\s<>"]+})
      return unless match

      new(parse(match[0]))
    rescue URI::Error, InvalidUrl
      nil
    end

    ##
    # Creates a URL from an already-absolute URL string.
    #
    # @param url_string [String, Html2rss::Url] the absolute URL to parse
    # @return [Url] the parsed and normalized URL
    # @raise [InvalidUrl] if the URL is not absolute or cannot be parsed
    def self.from_absolute(url_string)
      return url_string if url_string.is_a?(self)

      new(parse(text_of(url_string))).tap do |url|
        raise InvalidUrl, 'URL must be absolute' unless url.absolute?
      end
    rescue URI::Error
      raise InvalidUrl, 'URL must be absolute'
    end

    ##
    # Creates a URL for channel use with validation.
    # Validates that the URL meets channel requirements (absolute, no @, supported schemes).
    #
    # @param url_string [String] the URL string to validate and parse
    # @return [Url] the validated and parsed URL
    # @raise [InvalidUrl] if the URL doesn't meet channel requirements
    # @example Creating a channel URL
    #   Url.for_channel('https://example.com')
    #   # => #<Html2rss::Url:... @uri=#<URI::Generic https://example.com>>
    # @example Invalid channel URL
    #   Url.for_channel('/relative/path')
    #   # => raises InvalidUrl: "URL must be absolute"
    def self.for_channel(url_string)
      stripped = url_string.to_s.lstrip
      return nil if stripped.empty?

      from_absolute(stripped).tap { validate_channel_url(_1) }
    end

    ##
    # Creates an absolute http(s) URL, for example for a channel image.
    #
    # @param url_string [String, Html2rss::Url] the URL to validate and parse
    # @return [Url] the validated and parsed URL
    # @raise [InvalidUrl] if the URL is not absolute or not http(s)
    def self.from_absolute_web(url_string)
      from_absolute(url_string).tap { validate_scheme(_1) }
    end

    ##
    # The one resolver for a declared web reference (a media file, an item link, a player +src+, an
    # advertised feed): +ref+ resolved against +base_url+ when relative, kept only when http(s) ({#web?}).
    # A +javascript:+, +data:+, +ftp:+ or +mailto:+ reference, or a relative one without a base, names none.
    # Slashes missing from an http(s) reference are read as a browser does (+https:/x.com/a+ is +https://x.com/a+).
    #
    # @param ref [String, Html2rss::Url, nil] an absolute or relative URL, possibly padded with whitespace
    # @param base_url [String, Html2rss::Url, nil] the document the reference appears in
    # @param web_only [Boolean] keep only http(s); +false+ also keeps other schemes (+mailto:+ and the like)
    # @return [Url, nil] the absolute URL, or nil when +ref+ is blank, unparseable or (with +web_only+)
    #   not http(s)
    def self.resolve_web(ref, base_url = nil, web_only: true)
      return unless ref.to_s.match?(/\S/)

      url = from_relative(ref, base_url)
      url if url.web? || !web_only
    rescue InvalidUrl
      nil
    end

    ##
    # Extracts a base URL from HTML metadata tags.
    #
    # @param html [String] raw HTML content
    # @return [Url, nil] the extracted absolute URL, or nil if none is found
    def self.extract_from_html(html)
      doc = Nokogiri::HTML5(html)
      tags = { 'link[rel="canonical"]' => 'href', 'meta[property="og:url"]' => 'content',
               'meta[name="twitter:url"]' => 'content', 'base[href]' => 'href' }
      tags.each do |sel, attr|
        val = doc.at_css(sel)&.[](attr)
        return from_absolute(val)
      rescue InvalidUrl
        nil
      end
      nil
    end

    ##
    # Validates that a URL meets channel requirements.
    #
    # @param url [Url] the URL to validate
    # @raise [InvalidUrl] if the URL doesn't meet channel requirements
    def self.validate_channel_url(url)
      has_forbidden_at = url.user
      has_forbidden_at ||= [url.query, url.fragment].compact.any? { |value| value.include?('@') }
      raise InvalidUrl, 'URL must not contain an @ character' if has_forbidden_at

      validate_scheme(url)
    end

    def self.validate_scheme(url)
      return if url.web?

      raise InvalidUrl, "URL scheme '#{url.scheme}' is not supported"
    end

    private_class_method :validate_channel_url, :validate_scheme

    ##
    # Upcases the hex digits of every percent-escape (+%d9%81+ to +%D9%81+) without decoding anything: the
    # one owner of escape-case equivalence for URL comparison keys, GUIDs and dedup fingerprints.
    #
    # @param text [String]
    # @return [String] +text+ with escapes in upper case
    def self.upcase_escapes(text) = text.gsub(/%\h\h/, &:upcase)

    ##
    # The wrapped URI stays private; mutating operations re-parse a reassembled string, because the parser
    # keeps per-parse state and a shared one is not thread-safe.
    #
    # @param uri [URI::Generic] the URI the WHATWG parser produced (internal use only)
    def initialize(uri)
      @uri = uri
      @path_segments = path.split('/').reject(&:empty?).freeze
      freeze
    end

    # @return [String] normalized URL string
    def to_s = @uri.to_s

    # @return [String, nil] URI scheme, for example `http` or `https`
    def scheme = @uri.scheme

    # @return [String, nil] URI host component
    def host = @uri.host

    # @return [String, nil] userinfo user, without the password
    def user = @uri.user

    # Registrable domain (eTLD+1). Same-site hosts like www.example.com and news.example.com
    # share `example.com`. IP literals stay the host so 1.2.3.4 is not treated as `3.4`.
    #
    # @return [String, nil]
    def domain
      return host if ip_address_host?

      PublicSuffix.domain(host, list: PUBLIC_SUFFIX_LIST, ignore_private: true) || host
    end

    # @return [Integer, nil] explicit port; nil when the URL has none or uses the scheme's default
    def port = (@uri.port unless @uri.port == @uri.default_port)

    # @return [String] path component; the opaque part of a URL without a hierarchical path (+mailto:a@b+)
    def path = @uri.path || @uri.opaque

    # @return [String, nil] URI query string without leading `?`
    def query = @uri.query

    # @return [String, nil] URI fragment without leading `#`
    def fragment = @uri.fragment

    # @return [Boolean] whether the URL includes scheme and host
    def absolute? = @uri.absolute?

    # @return [Boolean] whether the URL is an http(s) URL ({SUPPORTED_SCHEMES}; the parser guarantees a host), the
    #   only kind a feed ships as a link, enclosure or player source
    def web? = SUPPORTED_SCHEMES.include?(scheme)

    ##
    # Returns the URL query string as a hash of string keys and values.
    #
    # @return [Hash{String => String}] normalized query parameters
    def query_values
      query_params.to_h do |pair|
        name, _, value = pair.partition('=')
        [CGI.unescape(name).scrub, CGI.unescape(value).scrub]
      end
    end

    ##
    # Returns the URL path split into non-empty segments.
    #
    # @return [Array<String>] normalized path segments
    attr_reader :path_segments

    ##
    # Path segments as plain text: percent-decoded, scrubbed and NFC-normalized (for matching words and digits).
    #
    # @return [Array<String>] decoded path segments
    def decoded_path_segments
      path_segments.map do |segment|
        decoded = CGI.unescapeURIComponent(segment).scrub
        decoded.ascii_only? ? decoded : decoded.unicode_normalize(:nfc)
      end
    end

    ##
    # Returns a copy of the URL with the provided path.
    #
    # @param path [String] normalized absolute path
    # @return [Url] a new URL with the updated path
    def with_path(path)
      reassembled(path:)
    end

    ##
    # Returns a copy of the URL with the fragment removed (dedup / self-link identity).
    #
    # @return [Url] this URL when already fragment-free; otherwise a new URL
    def without_fragment
      fragment ? reassembled(fragment: nil) : self
    end

    ##
    # Returns a copy of the URL with {TRACKING_PARAM} query params removed; the remaining
    # params keep their order. A fragment shaped +name=value+ with a tracking name (+#ref=rss+) goes too;
    # a plain anchor (+#section+) stays. A Google or Facebook redirector link is first replaced by its
    # absolute http(s) target (up to {MAX_UNWRAPS} levels); a wrapper without one stays as it is.
    #
    # @return [Url] this URL when it carries no tracking param, fragment or redirector; otherwise a new URL
    def without_tracking_params
      url = unwrapped.without_query_params { tracking_param?(_1) }
      url.tracking_fragment? ? url.without_fragment : url
    end

    ##
    # Returns a copy of the URL with the query params named in +names+ removed; the remaining
    # params keep their order.
    #
    # @param names [Set<String>] query param names to drop
    # @return [Url] this URL when it carries none of them; otherwise a new URL
    def without_params(names)
      folded = folded_names(names)
      without_query_params { folded.include?(self.class.upcase_escapes(param_name(_1))) }
    end

    ##
    # Returns a copy of the URL with the provided scheme.
    #
    # @param scheme [String] for example +https+
    # @return [Url] a new URL with the updated scheme
    def with_scheme(scheme)
      reassembled(scheme:)
    end

    ##
    # Returns a copy of the URL with the provided query values.
    #
    # @param values [Hash{String, Symbol => #to_s}] query parameters to assign
    # @return [Url] a new URL with the updated query string
    def with_query_values(values)
      pairs = values.to_h { |name, value| [name.to_s, value.to_s] }.sort
      reassembled(query: pairs.map { |name, value| "#{encode_query(name)}=#{encode_query(value)}" }.join('&'))
    end

    ##
    # Returns a titleized representation of the URL with prefixed host.
    # Creates a channel title by combining host and path information.
    # Useful for RSS channel titles that need to identify the source.
    #
    # @return [String] the titleized channel URL
    # @example With path
    #   url = Url.from_absolute('https://example.com/foo-bar/baz')
    #   url.channel_titleized # => "example.com: Foo Bar Baz"
    # @example Without path (root URL)
    #   url = Url.from_absolute('https://example.com')
    #   url.channel_titleized # => "example.com"
    def channel_titleized
      nicer_path = CGI.unescapeURIComponent(path).split('/').reject(&:empty?)

      nicer_path.any? ? "#{host}: #{nicer_path.map(&:capitalize).join(' ')}" : host
    end

    ##
    # Compares this URL with another URL for equality.
    # URLs are considered equal if their string representations are the same.
    #
    # @param other [Url] the other URL to compare with
    # @return [Integer] -1, 0, or 1 for less than, equal, or greater than
    def <=>(other) = comparison_key <=> self.class.upcase_escapes(other.to_s)

    ##
    # Returns true if this URL is equal to another URL.
    #
    # @param other [Object] the other object to compare with
    # @return [Boolean] true if the URLs are equal
    def ==(other) = other.is_a?(Url) && comparison_key == other.comparison_key
    alias eql? ==

    ##
    # Whether +other+ names the same document (trailing slash and fragment ignored).
    # Differs from {#==}: `/blog` and `/blog/` match; query strings must still match.
    #
    # @param other [Object]
    # @return [Boolean]
    def same_document?(other)
      return false unless other.is_a?(Url)

      document_identity == other.document_identity
    end

    ##
    # Returns the hash code for this URL.
    #
    # @return [Integer] the hash code
    def hash = comparison_key.hash

    ##
    # Returns a string representation of the URL for debugging.
    #
    # @return [String] the debug representation
    def inspect = "#<#{self.class}:#{object_id} @uri=#{@uri.inspect}>"

    ##
    # "Same article" key: {#article_location} and the sorted query params minus {TRACKING_PARAM}
    # and +ignoring+. Scheme, fragment, trailing slash, tracking params, and param order are
    # ignored, so +http://example.com/a+ and +https://example.com/a/?utm_source=x#top+ share it;
    # every other query param stays significant unless the caller names it in +ignoring+ (the page's
    # placement params, {AutoSource::PageLinks#identity}). Keys page placement, self-link rejection,
    # and feed-item dedupe, unlike {#same_document?}, which stays scheme- and query-exact.
    #
    # @param ignoring [Set<String>] extra query param names that never make a new article
    # @return [Array] equal for URLs naming the same article
    def article_identity(ignoring: NO_NAMES) = [*article_location, identity_params(ignoring:)]

    ##
    # Whether +other+ links the same article as this URL when the two come from different sources (a page
    # link and a feed item): the slash-stripped path matches and one side's {#article_params} include all
    # of the other's, so a param only one side adds (a feed-only tracking or placement param) is ignored
    # while a differing one (+?id=1+ vs +?id=2+) is not. Host and port are ignored, unlike {#article_identity}.
    #
    # @param other [Url]
    # @return [Boolean]
    def same_article?(other)
      return false unless article_location.last == other.article_location.last

      mine = identity_params
      theirs = other.identity_params
      (mine - theirs).empty? || (theirs - mine).empty?
    end

    ##
    # The part of {#article_identity} before the query: host, port, and slash-stripped path.
    #
    # @return [Array] equal for URLs on one page path
    def article_location = [host, port, self.class.upcase_escapes(path.chomp('/'))]

    ##
    # The sorted non-tracking query pairs, less +ignoring+ names: the query part of {#article_identity}.
    #
    # @param ignoring [Set<String>] extra query param names to leave out
    # @return [Array<String>] raw +key=value+ pairs; the shared empty list without a query
    def article_params(ignoring: NO_NAMES)
      return NO_PARAMS unless query

      folded = folded_names(ignoring)
      query_params.reject { tracking_param?(_1) || folded.include?(self.class.upcase_escapes(param_name(_1))) }.sort
    end

    protected

    # {#article_params} with escapes upcased and re-sorted: the query part of {#article_identity}, so two
    # spellings of one param compare equal while {#article_params} stays raw for callers that rebuild URLs.
    #
    # @param ignoring [Set<String>] extra query param names to leave out
    # @return [Array<String>]
    def identity_params(ignoring: NO_NAMES) = article_params(ignoring:).map { self.class.upcase_escapes(_1) }.sort

    # @return [Url, nil] the absolute http(s) URL a Google or Facebook redirector link points to, else nil
    def redirect_target
      _, _, names = REDIRECTORS.find { |site, route, _| route == path && site.match?(domain) }
      values = query_values
      self.class.resolve_web(names&.filter_map { values[_1] }&.first)
    end

    # +#name=value+ fragment whose name is a tracker.
    def tracking_fragment? = fragment.to_s.include?('=') && tracking_param?(fragment)

    # A copy without the query pairs the block selects; self when it selects none.
    def without_query_params(&)
      return self if query_params.none?(&)

      remaining = query_params.reject(&).join('&')
      reassembled(query: remaining.empty? ? nil : remaining)
    end

    # Same-document key: scheme, authority, slash-stripped path, and query (fragment omitted).
    # Two URLs share it exactly when {#same_document?} holds.
    #
    # @return [String]
    def document_identity
      self.class.upcase_escapes("#{scheme}\0#{@uri.authority}\0#{path.chomp('/')}\0#{query}")
    end

    # The text equality, hashing and ordering compare: {#to_s} with percent-escape hex upcased, since
    # RFC 3986 6.2.2.1 reads +%2f+ and +%2F+ as one byte. Escapes are never decoded, and {#to_s} keeps the case written.
    #
    # @return [String]
    def comparison_key = self.class.upcase_escapes(to_s)

    private

    # +names+ with escapes upcased, so a name matches whichever escape case a URL spells it in.
    def folded_names(names) = names.empty? ? names : names.to_set { self.class.upcase_escapes(_1) }

    # @return [Array<String>] raw +key=value+ query pairs, in source order
    def query_params = query ? query.split('&') : NO_PARAMS

    def tracking_param?(pair) = TRACKING_PARAM.match?(param_name(pair))

    def param_name(pair) = pair.partition('=').first

    # The redirector's target, repeatedly, at most {MAX_UNWRAPS} times; self when none applies.
    def unwrapped
      url = self
      MAX_UNWRAPS.times { url = url.redirect_target || break }
      url
    end

    # Percent-encodes everything but unreserved characters, so a name or value survives {#query_values}.
    def encode_query(text)
      text.gsub(/[^A-Za-z0-9\-._~]/) { _1.bytes.map { |byte| format('%%%02X', byte) }.join }
    end

    # A copy with some parts replaced, re-parsed from the reassembled text.
    def reassembled(scheme: self.scheme, path: self.path, query: self.query, fragment: self.fragment)
      authority = to_s.partition(/[?#]/).first.delete_prefix("#{self.scheme}:").delete_suffix(self.path)
      text = "#{scheme}:#{authority}#{path}"
      text += "?#{query}" if query
      text += "##{fragment}" if fragment
      self.class.from_absolute(text)
    end

    def ip_address_host?
      !IPAddr.new(host).nil?
    rescue IPAddr::Error
      false
    end
  end
end
