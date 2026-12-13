# frozen_string_literal: true

module Html2rss
  ##
  # The site or the request policy refused the fetch (blocked surface, private network, cross-origin follow-up).
  # Callers rescue the category; {Error#kind} names the closed {ErrorKind}.
  class BlockedError < Error
    # @return [Symbol]
    def kind = :blocked
  end
end
