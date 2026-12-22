# frozen_string_literal: true

require 'httpx'

module Html2rss
  class RequestService
    ##
    # HTTPX plugin that declines every Alternative Service (RFC 7838 section 2: a client may ignore any
    # alternative; HTTP/2 +ALTSVC+ frames follow the same rule, RFC 7838 section 4).
    #
    # HTTPX maps an advertised +h3+ to a plain +https+ origin it cannot speak HTTP/3 on, so the only effect
    # of honouring +Alt-Svc: h3=":443"+ is a second connection to the same origin and a GOAWAY on the first.
    # With +resolver_class: :system+ the first redirect response that carries the header leaves the request
    # for the redirect target on that second connection, which never resolves, so the whole deadline passes
    # (a Cloudflare site that redirects its root, such as blog.mozilla.org). One fetch has no later request
    # that an alternative could serve faster, so declining costs nothing.
    #
    # The override replaces a private HTTPX 1.9 method; a spec pins that it still exists.
    module AltSvcOptOut
      # Connection hooks.
      module ConnectionMethods
        private

        # Both Alt-Svc paths (response header, HTTP/2 +ALTSVC+ frame) end here.
        # @return [nil] no alternative connection is built
        def build_altsvc_connection(*); end
      end
    end
  end
end
