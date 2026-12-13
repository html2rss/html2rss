# frozen_string_literal: true

module Html2rss
  ##
  # A caller-supplied config, option, selector or URL is wrong: fix the input; repeating it fails the same way.
  # Callers rescue the category; {Error#kind} names the closed {ErrorKind}.
  class ConfigError < Error
    # @return [Symbol]
    def kind = :config
  end
end
