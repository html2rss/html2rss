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
        # No Content-Type and no charset: like a browser opening a file, the body decides its type (MimeType::Sniffer),
        # and the BOM or a <meta> declaration decides its charset (see Charset).
        Response.new(
          body:,
          url: ctx.url,
          status: 200
        )
      end
    end
  end
end
