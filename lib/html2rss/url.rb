# frozen_string_literal: true

require 'addressable/uri'
require 'cgi'
require 'nokogiri'
require 'public_suffix'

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

    # Regular expression for basic URI format validation
    URI_REGEXP = Addressable::URI::URIREGEX
    # Schemes accepted by channel URL validation.
    SUPPORTED_SCHEMES = %w[http https].to_set.freeze
    SCHEME_PREFIX = /\A([a-z][a-z0-9+.-]*):/i
    private_constant :SCHEME_PREFIX

    # One DNS label: 1-63 letters, digits, underscores and inner hyphens (IDN labels arrive punycoded).
    DNS_LABEL = '[a-z0-9_](?:[a-z0-9_-]{0,61}[a-z0-9_])?'
    DNS_NAME = /\A(?:#{DNS_LABEL}\.)*#{DNS_LABEL}\z/i
    OCTET = '(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)'
    IPV4 = /\A(?:#{OCTET}\.){3}#{OCTET}\z/
    # A dotted IPv4 ending an IPv6 text form: it stands for the last two groups.
    IPV6_IPV4_TAIL = /(?<=:)(?:#{OCTET}\.){3}#{OCTET}\z/
    # One IPv6 group: 1-4 hex digits.
    IPV6_GROUP = /\A\h{1,4}\z/
    NUMERIC_LAST_LABEL = /(?:\A|\.)\d+\z/
    MAX_HOST_LENGTH = 253
    # A URL string +Addressable::URI#normalize+ returns unchanged (see {.normalized}); anything else is normalized.
    NORMAL_FORM = %r{
      \Ahttps?://(?![^/]*xn--)[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?
      (?:(?:/[A-Za-z0-9_~-]+(?:\.[A-Za-z0-9_~-]+)*)+/?|/)
      (?:\?[A-Za-z0-9_=&/~-]+)?\z
    }x
    # A host Addressable keeps as +example.com:80+ for +http://example.com:80:+; normalizing would re-read it as
    # a port. Only a bracketed IPv6 literal may contain a colon.
    STRAY_COLON = /\A(?!\[[^\]]*\]\z)[^:]*:/
    private_constant :STRAY_COLON, :NORMAL_FORM, :DNS_LABEL, :DNS_NAME, :OCTET, :IPV4, :NUMERIC_LAST_LABEL,
                     :MAX_HOST_LENGTH

    ##
    # Creates a URL from a relative path and base URL.
    #
    # @param relative_url [String, Html2rss::Url] the relative URL to resolve
    # @param base_url [String, Html2rss::Url] the base URL to resolve against
    # @return [Url] the resolved, normalized absolute URL
    # @raise [InvalidUrl] if the URL cannot be parsed
    def self.from_relative(relative_url, base_url)
      url = parse(text_of(relative_url).strip, text_of(base_url)[SCHEME_PREFIX, 1])
      return new(normalized(url)) if url.absolute?

      join_parsed_base(base_url, url)
    rescue Addressable::URI::InvalidURIError
      raise InvalidUrl, 'URL could not be parsed'
    end

    # @param base_url [String, Url]
    # @param url [Addressable::URI]
    # @return [Url]
    def self.join_parsed_base(base_url, url)
      uri = Addressable::URI.parse(base_url.to_s)
      new(normalized(uri.join(url)))
    end
    private_class_method :join_parsed_base

    # @param value [#to_s] raw URL input
    # @return [String] +value+ as text
    # @raise [Addressable::URI::InvalidURIError] if the text is not valid in its encoding
    def self.text_of(value)
      value.to_s.tap do |text|
        raise Addressable::URI::InvalidURIError unless text.valid_encoding?
      end
    end
    private_class_method :text_of

    # +uri.normalize+, skipped when +uri+ is already in the one shape normalization leaves alone: a lowercase
    # http(s) host without port or userinfo, a path of unreserved characters without dot or empty segments,
    # and an optional query of unreserved characters (no percent escape, no fragment).
    #
    # @param uri [Addressable::URI] an absolute URI
    # @return [Addressable::URI]
    # @raise [Addressable::URI::InvalidURIError] if the host has a stray colon, or a percent escape in it
    #   decodes to invalid UTF-8
    def self.normalized(uri)
      return uri if NORMAL_FORM.match?(uri.to_s)
      raise Addressable::URI::InvalidURIError if uri.host&.match?(STRAY_COLON)

      begin
        uri.normalize
      rescue ArgumentError
        raise Addressable::URI::InvalidURIError
      end
    end
    private_class_method :normalized

    ##
    # The one parse entry. Like browsers (WHATWG URL), a backslash before the query or fragment of an
    # http(s) URL is a path separator: +files\a.pdf+ is +files/a.pdf+ and +https:\\example.com\x+ is
    # +https://example.com/x+. A backslash ends the authority, so +https://example.com\@host.example/+
    # keeps +example.com+ as host. Query and fragment, and non-http(s) URLs, are left untouched.
    #
    # @param text [String] raw URL or reference
    # @param base_scheme [String, nil] scheme a scheme-less +text+ resolves against
    # @return [Addressable::URI]
    # @raise [Addressable::URI::InvalidURIError]
    def self.parse(text, base_scheme = nil)
      return Addressable::URI.parse(text) unless text.include?('\\') && web_scheme?(text, base_scheme)

      head, separator, tail = text.partition(/[?#]/)
      Addressable::URI.parse("#{head.tr('\\', '/')}#{separator}#{tail}")
    end
    private_class_method :parse

    # @return [Boolean] whether +text+, or the +base_scheme+ a scheme-less +text+ resolves against, is http(s)
    def self.web_scheme?(text, base_scheme)
      SUPPORTED_SCHEMES.include?((text[SCHEME_PREFIX, 1] || base_scheme)&.downcase)
    end
    private_class_method :web_scheme?

    ##
    # Creates a URL by sanitizing a raw URL string.
    # Removes spaces and extracts the first valid URL from the string. An http(s) URL without a host
    # (+http:///a.jpg+) is none; +mailto:+ has no host by design and stays.
    #
    # @param raw_url [String] the raw URL string to sanitize
    # @return [Url, nil] the sanitized URL, or nil if no valid URL found
    def self.sanitize(raw_url)
      match = text_of(raw_url).match(%r{(?:https?:[/\\]{2}|ftp://|mailto:)[^\s<>"]+})
      return unless match

      url = new(normalized(parse(match[0])))
      url if url.web? || !SUPPORTED_SCHEMES.include?(url.scheme)
    rescue Addressable::URI::InvalidURIError, InvalidUrl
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

      new(normalized(parse(text_of(url_string).lstrip))).tap do |url|
        raise InvalidUrl, 'URL must be absolute' unless url.absolute?
      end
    rescue Addressable::URI::InvalidURIError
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
    #   # => #<Html2rss::Url:... @uri=#<Addressable::URI:... URI:https://example.com>>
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
    # An http(s) one without a host (+https:/x.com/a+, +https:x.com/a+, +http:///a+) names none in either mode:
    # http(s) requires one (RFC 3986, WHATWG URL), while +mailto:+ and the like have none by design.
    #
    # @param ref [String, Html2rss::Url, nil] an absolute or relative URL, possibly padded with whitespace
    # @param base_url [String, Html2rss::Url, nil] the document the reference appears in
    # @param web_only [Boolean] keep only http(s); +false+ also keeps other schemes (+mailto:+ and the like)
    # @return [Url, nil] the absolute URL, or nil when +ref+ is blank, unparseable, a host-less http(s) URL or
    #   (with +web_only+) not http(s)
    def self.resolve_web(ref, base_url = nil, web_only: true)
      return unless ref.to_s.match?(/\S/)

      url = from_relative(ref, base_url)
      url if url.web? || !(web_only || SUPPORTED_SCHEMES.include?(url.scheme))
    rescue InvalidUrl
      nil
    end

    ##
    # Extracts a base URL from HTML metadata tags.
    #
    # @param html [String] raw HTML content
    # @return [Url, nil] the extracted absolute URL, or nil if none is found
    def self.extract_from_html(html)
      doc = Nokogiri::HTML(html)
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
      raise InvalidUrl, 'URL must have a host' if SUPPORTED_SCHEMES.include?(url.scheme)

      raise InvalidUrl, "URL scheme '#{url.scheme}' is not supported"
    end

    private_class_method :validate_channel_url, :validate_scheme

    ##
    # The wrapped URI stays unfrozen and private: freezing makes Addressable recompute every
    # normalized part that +normalize+ just produced. Mutating operations dup first.
    #
    # @param uri [Addressable::URI] the normalized Addressable::URI (internal use only)
    def initialize(uri)
      raise InvalidUrl, 'URL host is invalid' unless valid_host?(uri.host)

      @uri = uri
      @path_segments = path.split('/').reject(&:empty?).freeze
      freeze
    end

    # @return [String] normalized URL string
    def to_s = @uri.to_str

    # @return [String, nil] URI scheme, for example `http` or `https`
    def scheme = @uri.scheme

    # @return [String, nil] URI host component
    def host = @uri.host

    # @return [String, nil] userinfo user, without the password
    def user = @uri.user

    # Registrable domain (eTLD+1). Same-site hosts like www.example.com and news.example.com
    # share `example.com`. An IPv4 literal stays the host so 1.2.3.4 is not treated as `3.4`; an IPv6 literal has
    # no registrable domain, so it falls back to the host as well.
    #
    # @return [String, nil]
    def domain
      return host if IPV4.match?(host)

      PublicSuffix.domain(host, list: PUBLIC_SUFFIX_LIST, ignore_private: true) || host
    end

    # @return [Integer, nil] URI port component
    def port = @uri.port

    # @return [String, nil] URI path component
    def path = @uri.path

    # @return [String, nil] URI query string without leading `?`
    def query = @uri.query

    # @return [String, nil] URI fragment without leading `#`
    def fragment = @uri.fragment

    # @return [Boolean] whether the URL includes scheme and host
    def absolute? = @uri.absolute?

    # @return [Boolean] whether the URL is an absolute http(s) URL ({SUPPORTED_SCHEMES}) with a host, the only
    #   kind a feed ships as a link, enclosure or player source
    def web? = SUPPORTED_SCHEMES.include?(scheme) && !host.to_s.empty?

    ##
    # Returns the URL query string as a hash of string keys and values.
    #
    # @return [Hash{String => String}] normalized query parameters
    def query_values = @uri.query_values || {}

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
        decoded = Addressable::URI.unencode_component(segment).force_encoding(Encoding::UTF_8).scrub
        decoded.ascii_only? ? decoded : decoded.unicode_normalize(:nfc)
      end
    end

    ##
    # Returns a copy of the URL with the provided path.
    #
    # @param path [String] normalized absolute path
    # @return [Url] a new URL with the updated path
    def with_path(path)
      uri = @uri.dup
      uri.path = path
      self.class.from_absolute(uri)
    end

    ##
    # Returns a copy of the URL with the fragment removed (dedup / self-link identity).
    #
    # @return [Url] this URL when already fragment-free; otherwise a new URL
    def without_fragment
      fragment ? self.class.from_absolute(@uri.omit(:fragment)) : self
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
    def without_params(names) = without_query_params { names.include?(param_name(_1)) }

    ##
    # Returns a copy of the URL with the provided scheme.
    #
    # @param scheme [String] for example +https+
    # @return [Url] a new URL with the updated scheme
    def with_scheme(scheme)
      uri = @uri.dup
      uri.scheme = scheme
      self.class.from_absolute(uri)
    end

    ##
    # Returns a copy of the URL with the provided query values.
    #
    # @param values [Hash{String, Symbol => #to_s}] query parameters to assign
    # @return [Url] a new URL with the updated query string
    def with_query_values(values)
      uri = @uri.dup
      uri.query_values = values.transform_keys(&:to_s).transform_values(&:to_s)
      self.class.from_absolute(uri)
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
    def <=>(other) = to_s <=> other.to_s

    ##
    # Returns true if this URL is equal to another URL.
    #
    # @param other [Object] the other object to compare with
    # @return [Boolean] true if the URLs are equal
    def ==(other) = other.is_a?(Url) && to_s == other.to_s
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
    def hash = to_s.hash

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
    def article_identity(ignoring: NO_NAMES) = [*article_location, article_params(ignoring:)]

    ##
    # Whether +other+ links the same article as this URL when the two come from different sources (a page
    # link and a feed item): the slash-stripped path matches and one side's {#article_params} include all
    # of the other's, so a param only one side adds (a feed-only tracking or placement param) is ignored
    # while a differing one (+?id=1+ vs +?id=2+) is not. Host and port are ignored, unlike {#article_identity}.
    #
    # @param other [Url]
    # @return [Boolean]
    def same_article?(other)
      return false unless path.chomp('/') == other.path.chomp('/')

      mine = article_params
      theirs = other.article_params
      (mine - theirs).empty? || (theirs - mine).empty?
    end

    ##
    # The part of {#article_identity} before the query: host, port, and slash-stripped path.
    #
    # @return [Array] equal for URLs on one page path
    def article_location = [host, port, path.chomp('/')]

    ##
    # The sorted non-tracking query pairs, less +ignoring+ names: the query part of {#article_identity}.
    #
    # @param ignoring [Set<String>] extra query param names to leave out
    # @return [Array<String>] raw +key=value+ pairs; the shared empty list without a query
    def article_params(ignoring: NO_NAMES)
      return NO_PARAMS unless query

      query_params.reject { tracking_param?(_1) || ignoring.include?(param_name(_1)) }.sort
    end

    protected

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

      uri = @uri.dup
      uri.query = query_params.reject(&).join('&')
      self.class.from_absolute(uri)
    end

    # Same-document key: scheme, authority, slash-stripped path, and query (fragment omitted).
    # Two URLs share it exactly when {#same_document?} holds.
    #
    # @return [String]
    def document_identity
      "#{scheme}\0#{@uri.authority}\0#{path.chomp('/')}\0#{query}"
    end

    private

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

    ##
    # The one host rule: no host (relative or opaque URL), a DNS name, an IPv4 literal, or a bracketed IPv6
    # literal that parses. Addressable's +normalize+ already strips a trailing dot; a Unicode host is checked in
    # its punycode form. An IPv4 octet has no leading zero (+01.2.3.4+, +0177.0.0.1+): readers disagree on
    # whether that is decimal or octal, the classic shape of an address-guard bypass.
    #
    # @param host [String, nil]
    # @return [Boolean] truthy when valid
    def valid_host?(host)
      return true if host.nil? || host.empty?

      host = Addressable::IDNA.to_ascii(host) unless host.ascii_only?
      return ipv6_literal?(host) if host.start_with?('[')

      dns_name_or_ipv4?(host)
    end

    # A bracketed IPv6 literal in RFC 4291 text form (section 2.2): 1-4 hex digit groups, one +::+ at most,
    # an optional trailing dotted IPv4, no zone id and no prefix length.
    def ipv6_literal?(host)
      text = host[/\A\[(.+)\]\z/, 1]
      return false unless text

      head, compressed, tail = text.sub(IPV6_IPV4_TAIL, '0:0').partition('::')
      groups = [head, tail].flat_map { _1.empty? ? [] : _1.split(':', -1) }
      groups.all?(IPV6_GROUP) && (compressed.empty? ? groups.size == 8 : groups.size < 8)
    end

    def dns_name_or_ipv4?(name)
      return IPV4.match?(name) if NUMERIC_LAST_LABEL.match?(name)

      name.length <= MAX_HOST_LENGTH && DNS_NAME.match?(name)
    end
  end
end
