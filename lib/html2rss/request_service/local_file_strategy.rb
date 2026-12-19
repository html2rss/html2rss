# frozen_string_literal: true

module Html2rss
  class RequestService
    ##
    # Strategy to read a local HTML file (CLI `--input`).
    #
    # Intentionally skips remote budget/policy preflight and the body guard
    # postflight: this adapter never opens a network connection. SSRF controls
    # remain on remote strategies; do not use this adapter for remote URLs.
    class LocalFileStrategy < Strategy
      # File extension => the Content-Type a server would send for it.
      CONTENT_TYPES = {
        '.html' => 'text/html', '.htm' => 'text/html', '.xhtml' => 'application/xhtml+xml',
        '.json' => 'application/json', '.xml' => 'application/xml',
        '.rss' => 'application/rss+xml', '.atom' => 'application/atom+xml'
      }.freeze
      private_constant :CONTENT_TYPES

      private

      def skip_preflight? = true

      def skip_postflight? = true

      # Local files never open a socket; keep filesystem errors as wire classes.
      def connection_error?(_error) = false

      ##
      # @return [Response] the mock response wrapped around the file contents
      # @raise [InvalidOption] if the local file path is missing
      # @raise [Errno::ENOENT] if the file does not exist
      def fetch
        file_path = ctx.request[:local_file_path]
        raise InvalidOption, 'Local file path is required for local_file strategy' unless file_path

        body = File.read(file_path, encoding: Encoding::UTF_8)
        # No charset: like a browser opening a file, the BOM or a <meta> declaration decides it (see Charset).
        # The extension stands in for the Content-Type; an unknown one leaves it unlabeled, so the body is sniffed.
        Response.new(
          body:,
          headers: content_type_for(file_path),
          url: ctx.url,
          status: 200
        )
      end

      # @return [Hash] the +content-type+ header the extension names; empty for an unknown extension
      def content_type_for(file_path)
        type = CONTENT_TYPES[File.extname(file_path).downcase]
        type ? { 'content-type' => type } : {}
      end
    end
  end
end
