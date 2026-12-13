# frozen_string_literal: true

module Html2rss
  ##
  # The process environment lacks something the request needs (a strategy service URL, an optional gem):
  # fix the deployment.
  # Callers rescue the category; {Error#kind} names the closed {ErrorKind}.
  class EnvironmentError < Error
    # @return [Symbol]
    def kind = :environment
  end
end
