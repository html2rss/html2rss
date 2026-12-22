# frozen_string_literal: true

require 'json'

# The web-platform-tests URL data (spec/fixtures/wpt/url, pinned commit in its README), split into the cases
# Html2rss::Url must pass and the known failures.
module WptUrlCases
  PATH = File.expand_path('../fixtures/wpt/url/urltestdata.json', __dir__)

  # [input, base] of the cases uri-whatwg_parser gets wrong: it serializes a file URL with an empty host and a
  # leading "//" path as "file:///.//..." (expected "file:////..."). Each must still fail, so a parser fix
  # forces the entry out of this list. 974 of 987 cases pass at the pinned commit.
  KNOWN_FAILURES = [
    ['file:\\\\//', nil],
    ['file:\\\\\\\\', nil],
    ['file:\\\\\\\\?fox', nil],
    ['file:\\\\\\\\#guppy', nil],
    ['file://\\/localhost//cat', nil],
    ['/////mouse', 'file:///elephant'],
    ['file:////foo', nil],
    ['file:////one/two', 'file:///'],
    ['////one/two', 'file:///'],
    ['file:///.//', 'file:////'],
    ['file:.//p', nil],
    ['file:/.//p', nil],
    ['/\\//\\/a/../', 'file:///']
  ].freeze

  # @return [Array<Hash>] every case (the data also holds comment strings)
  def self.all = JSON.parse(File.read(PATH)).grep(Hash)

  # @return [Array<Hash>] the cases Html2rss::Url is known to get wrong
  def self.failing = all.select { |wpt| KNOWN_FAILURES.include?([wpt['input'], wpt['base']]) }

  # @return [Array<Hash>] the cases Html2rss::Url must pass
  def self.passing = all - failing

  # @param wpt [Hash] a case
  # @return [Boolean] whether Html2rss::Url parses it as the WHATWG data expects
  def self.parsed_as_expected?(wpt)
    url = if wpt['base']
            Html2rss::Url.from_relative(wpt['input'], wpt['base'])
          else
            Html2rss::Url.from_absolute(wpt['input'])
          end
    !wpt['failure'] && url.to_s == wpt['href']
  rescue Html2rss::InvalidUrl
    wpt['failure'] ? true : false
  end
end
