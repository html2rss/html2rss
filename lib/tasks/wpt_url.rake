# frozen_string_literal: true

require 'net/http'

namespace :wpt do
  desc 'Vendor the web-platform-tests URL data at WPT_SHA (default: the pinned commit in the README)'
  task :url do
    directory = File.expand_path('../../spec/fixtures/wpt/url', __dir__)
    readme = File.join(directory, 'README.md')
    sha = ENV.fetch('WPT_SHA') { File.read(readme)[/^SHA: (\h{40})$/, 1] }
    abort 'Set WPT_SHA to a web-platform-tests commit' unless sha

    uri = URI("https://raw.githubusercontent.com/web-platform-tests/wpt/#{sha}/url/resources/urltestdata.json")
    File.binwrite(File.join(directory, 'urltestdata.json'), Net::HTTP.get(uri))
    File.write(readme, File.read(readme).sub(/^SHA: \h{40}$/, "SHA: #{sha}"))
    puts "Vendored URL data at #{sha}"
  end
end
