# frozen_string_literal: true

module Html2rss
  ##
  # The page was fetched but no feed items could be extracted from it.
  # Callers rescue the category; {Error#kind} names the closed {ErrorKind}.
  class NoItemsError < Error
    # @return [Symbol]
    def kind = :empty
  end
end
