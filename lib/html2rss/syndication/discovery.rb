# frozen_string_literal: true

module Html2rss
  module Syndication
    ##
    # Finds an RSS/Atom/JSON Feed URL for a page via its alternates, feed-shaped links and same-origin
    # path guesses.
    #
    # Ports configs +probe_rss+ path/alternate logic onto {RequestSession#follow_up}.
    # Alternates are the +<link rel="alternate">+ elements anywhere in the page that {AlternateLinks} reads as
    # feeds (comment feeds and REST endpoints are skipped). They keep document order within two groups: those
    # whose title or URL hints audio ({AUDIO_HINT}) and the rest. On a page that shows podcast signals
    # ({PODCAST_PAGE_HINT} in its URL host, path or +<title>+, an +og:type+ matching {MEDIA_OG_TYPE},
    # or a {PODCAST_SCHEMA_TYPE} in its JSON-LD) the order is audio-hinted alternates, other
    # alternates, path guesses. On any other page it is other alternates, path guesses, then the
    # audio-hinted alternates, so a news page that advertises only a podcast feed does not become
    # a media feed. This is the one ordering owner: {.best_feed_url}, {.candidate_urls} and the
    # feed-resolution feed slot all read it. Alternates are fetched as +:advertised_feed+ with the
    # page's {RequestService::FeedAdvertisement}, so a feed the page advertises on another host
    # is followed (see {RequestService::Policy}); an alternate the page does not advertise, and every other
    # candidate, stays same-origin.
    #
    # Same-origin +<a href>+ links shaped like a feed URL ({AlternateLinks.anchor_hrefs}) are page evidence
    # weaker than an alternate and stronger than a guess, so they sit between the alternates and the path
    # guesses. Only when every candidate was probed and none was a feed, a +<meta http-equiv=refresh>+ target
    # is fetched once (one request, no further hop) and taken when it is a feed itself.
    module Discovery # rubocop:disable Metrics/ModuleLength -- discovery ordering + probe stay on one owner
      # Common feed path suffixes probed after head +rel=alternate+ hints.
      DEFAULT_PATHS = CandidateCatalog::FEED_PATHS
      # Word-ish podcast hint in a page's URL host, path or +<title>+ (plural allowed, case-insensitive). The
      # words are {Vocabulary}'s +podcast_word+ (words read with a letter boundary: Latin and Cyrillic) and
      # +podcast_unspaced+ (written without spaces, so no boundary).
      PODCAST_PAGE_HINT = /
        (?<![[:alpha:]])(?:#{Vocabulary.alternation(:podcast_word)})s?(?![[:alpha:]])
        |#{Vocabulary.alternation(:podcast_unspaced)}
      /ix
      # Word-ish audio hint in an alternate's title or URL (Podlove-style per-format podcast feeds): the podcast
      # words and audio file formats.
      AUDIO_HINT = /
        (?<![[:alpha:]])(?:#{Vocabulary.alternation(:podcast_word)}|mp3|m4a|aac|opus)s?(?![[:alpha:]])
        |#{Vocabulary.alternation(:podcast_unspaced)}
      /ix
      # +og:type+ values (+music.song+, +video.episode+, ...) marking a podcast or media page.
      MEDIA_OG_TYPE = /\A\s*(?:music|video)\./i
      # A JSON-LD +@type+ naming podcast content (short name or schema.org URL, alone or in an
      # array), matched on the script text anywhere in the page without parsing the JSON.
      PODCAST_SCHEMA_TYPE = %r{"@type"\s*:\s*(?:\[\s*(?:"[^"]*"\s*,\s*)*)?
                               "(?:https?://schema\.org/)?(?:PodcastSeries|PodcastEpisode|AudioObject)"}ix

      class << self
        ##
        # Probes candidates lazily and returns the first feedish URL.
        #
        # @param page_url [String, Html2rss::Url] page or origin URL
        # @param request_session [Html2rss::RequestSession] shared session for follow-ups
        # @param parsed_body [Nokogiri::HTML::Document, nil] parsed HTML when available
        # @param html [String, nil] raw HTML when a document is unavailable
        # @param extra_paths [Array<String>] additional path guesses
        # @param max_probes [Integer, nil] max candidate GETs (nil = uncapped)
        # @return [Html2rss::Url, nil]
        # rubocop:disable-next Metrics/ParameterLists -- discovery kwargs stay co-located
        def best_feed_url(page_url:, request_session:, parsed_body: nil, html: nil, extra_paths: [],
                          max_probes: nil)
          best_feed_response(page_url:, request_session:, parsed_body:, html:, extra_paths:, max_probes:)&.url
        end

        ##
        # The native feed of a page already fetched: the one entry point for the curation gates
        # (Recon, Capture, Test), so each reads the page's head alternates (cross-origin only
        # through its {RequestService::FeedAdvertisement}) before same-origin path guesses. The page
        # is the response's own URL, where a redirect landed, so relative alternates and the origin of
        # the follow-ups are the fetched page's, never the entry URL's.
        #
        # @param response [Html2rss::RequestService::Response] the fetched page; a non-HTML
        #   response contributes its raw body only
        # @param request_session [Html2rss::RequestSession] session for the probes
        # @return [Html2rss::Url, nil]
        def native_feed_url(response:, request_session:)
          parsed_body = response.parsed_body if response.html_response?
          best_feed_url(page_url: response.url, request_session:, parsed_body:, html: response.body)
        end

        ##
        # Like {.best_feed_url} but returns the validated syndication response for parsing.
        #
        # @param page_url [String, Html2rss::Url]
        # @param request_session [Html2rss::RequestSession]
        # @param parsed_body [Nokogiri::HTML::Document, nil]
        # @param html [String, nil]
        # @param extra_paths [Array<String>]
        # @param max_probes [Integer, nil] max candidate GETs (nil = uncapped)
        # @return [Html2rss::RequestService::Response, nil]
        # rubocop:disable-next Metrics/ParameterLists, Metrics/MethodLength -- discovery kwargs stay co-located
        def best_feed_response(page_url:, request_session:, parsed_body: nil, html: nil, extra_paths: [],
                               max_probes: nil)
          page = Html2rss::Url.from_absolute(page_url)
          doc = document(parsed_body)
          advertisement = RequestService::FeedAdvertisement.from_document(doc, page_url: page)
          candidates = candidates(page, advertisement, doc:, html:, extra_paths:)
          Log.debug("Syndication::Discovery: host=#{page.host} candidate_count=#{candidates.size}")

          (first_feedish_response(
            candidates, request_session:, origin_url: page, advertisement:, max_probes:
          ) || refreshed_feed_response(candidates, doc:, page:, request_session:, max_probes:)).tap do |response|
            next unless response

            Log.event(
              :info, 'syndication.discovery.selected',
              host: page.host,
              message: "Syndication::Discovery: host=#{page.host} selected_feed_url=#{response.url}"
            )
          end
        end

        ##
        # Ordered candidate feed URLs (head alternates, then path guesses; on a page without podcast
        # signals the audio-hinted alternates come after the guesses).
        #
        # @param page_url [String, Html2rss::Url]
        # @param parsed_body [Nokogiri::HTML::Document, nil]
        # @param html [String, nil]
        # @param extra_paths [Array<String>]
        # @return [Array<Html2rss::Url>]
        def candidate_urls(page_url:, parsed_body: nil, html: nil, extra_paths: [])
          page = Html2rss::Url.from_absolute(page_url)
          doc = document(parsed_body)
          advertisement = RequestService::FeedAdvertisement.from_document(doc, page_url: page)
          candidates(page, advertisement, doc:, html:, extra_paths:)
        end

        ##
        # @param response [Html2rss::RequestService::Response, nil]
        # @return [Boolean]
        def feedish?(response)
          return false unless response

          response.successful? && response.feed_response?
        end

        ##
        # Directory-relative feed path guesses for a page URL.
        #
        # @param page_url [String, Html2rss::Url]
        # @return [Array<String>] relative paths
        def page_dir_paths(page_url)
          path = Html2rss::Url.from_absolute(page_url).path
          return [] if path == '/'

          dir = path.sub(%r{/[^/]*$}, '/')
          ["#{dir}feed", "#{dir}rss.xml", "#{dir}atom.xml"]
        end

        private

        def first_feedish_response(urls, request_session:, origin_url:, advertisement:, max_probes: nil)
          scoped = max_probes.nil? ? urls.lazy : urls.lazy.take(max_probes)
          scoped.filter_map do |url|
            response = probe(url, request_session:, origin_url:, advertisement:)
            response if feedish?(response)
          end.first
        end

        # The one hop of last resort: only when no cap cut the probing short.
        def refreshed_feed_response(candidates, doc:, page:, request_session:, max_probes:)
          return if max_probes && candidates.size > max_probes
          return unless (target = absolute_url(page, AlternateLinks.refresh_href(doc)))

          response = probe(target, request_session:, origin_url: page, advertisement: nil)
          response if feedish?(response)
        end

        def probe(url, request_session:, origin_url:, advertisement:)
          if advertisement&.advertises?(url)
            request_session.follow_up(url:, relation: :advertised_feed, origin_url:, advertisement:)
          else
            request_session.follow_up(url:, relation: :auto_source, origin_url:)
          end
        rescue Html2rss::Error => error
          Log.debug("Syndication::Discovery: probe skipped host=#{origin_url.host} (#{error.class})")
          nil
        end

        def candidates(page, advertisement, doc:, html:, extra_paths:)
          leading, trailing = alternate_feed_urls(page, advertisement, doc:, html:)
          (leading + anchor_urls(page, doc) + path_guess_urls(page, extra_paths:) + trailing).uniq
        end

        # An HTML page without a parsed document still gets an (empty) advertisement.
        def document(parsed_body)
          parsed_body.is_a?(Nokogiri::HTML::Document) ? parsed_body : Nokogiri::HTML::Document.new
        end

        # @return [Array(Array, Array)] alternates ranked before the path guesses, and those after them
        def alternate_feed_urls(page, advertisement, doc:, html:)
          feeds = alternates(page, advertisement, doc)
          return [AlternateLinks.hrefs(html.to_s).filter_map { |href| absolute_url(page, href) }, []] if feeds.empty?

          audio, other = feeds.keys.partition { |url| AUDIO_HINT.match?("#{feeds.fetch(url)} #{url}") }
          podcast_page?(doc, page) ? [audio + other, []] : [other, audio]
        end

        # @return [Hash{Html2rss::Url => String}] alternate URL => title, in document order: same-origin ones,
        #   and those off the page origin only when the page advertises them (as +https+)
        def alternates(page, advertisement, doc)
          AlternateLinks.from_document(doc).each_with_object({}) do |link, acc|
            next unless (url = absolute_url(page, link.href))

            url = url.with_scheme('https') unless RequestService::Policy.same_origin?(url, page)
            acc[url] ||= link.title if advertisement.advertises?(url) || RequestService::Policy.same_origin?(url, page)
          end
        end

        def anchor_urls(page, doc)
          AlternateLinks.anchor_hrefs(doc).filter_map { |href| absolute_url(page, href) }
                        .select { |url| RequestService::Policy.same_origin?(url, page) }
        end

        # The page itself looks like a podcast page: cheap signals only (no request, no JSON parse).
        def podcast_page?(doc, page)
          PODCAST_PAGE_HINT.match?("#{page.host}#{page.path}") || PODCAST_PAGE_HINT.match?(doc.title) ||
            MEDIA_OG_TYPE.match?(doc.at_css('meta[property="og:type"]')&.[]('content')) ||
            Html::Probe.scripts(doc, Html::Probe::APPLICATION_LD_JSON).any? { PODCAST_SCHEMA_TYPE.match?(_1.text) }
        end

        def path_guess_urls(page, extra_paths:)
          paths = (page_dir_paths(page) + DEFAULT_PATHS + Array(extra_paths)).uniq
          paths.filter_map { |path| absolute_url(page, path) }
        end

        # @return [Html2rss::Url, nil] +path+ against +base+; nil for a blank, unparsable or non-web reference
        def absolute_url(base, path) = Html2rss::Url.resolve_web(path, base)
      end
    end
  end
end
