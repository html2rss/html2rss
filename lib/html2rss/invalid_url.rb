# frozen_string_literal: true

module Html2rss
  ##
  # A string cannot be parsed, resolved or requested as a valid URL (one class for {Url} parsing and
  # request validation alike).
  class InvalidUrl < ConfigError
    # @return [Symbol]
    def kind = :invalid_url
  end
end
