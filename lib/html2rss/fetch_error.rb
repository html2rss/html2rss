# frozen_string_literal: true

module Html2rss
  ##
  # Fetching a page failed (timeout, connection, upstream status or a request limit). Leaves override {#kind}.
  # Callers rescue the category; {Error#kind} names the closed {ErrorKind}.
  class FetchError < Error
    # @return [Symbol]
    def kind = :connection
  end
end
