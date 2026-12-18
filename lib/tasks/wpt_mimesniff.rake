# frozen_string_literal: true

require 'fileutils'
require 'net/http'

namespace :wpt do
  desc 'Vendor the web-platform-tests MIME type data at WPT_SHA (default: the pinned commit in the README)'
  task :mimesniff do
    directory = File.expand_path('../../spec/fixtures/wpt/mimesniff', __dir__)
    readme = File.join(directory, 'README.md')
    sha = ENV.fetch('WPT_SHA') { File.read(readme)[/^SHA: (\h{40})$/, 1] }
    abort 'Set WPT_SHA to a web-platform-tests commit' unless sha

    %w[mime-types generated-mime-types].each do |name|
      uri = URI("https://raw.githubusercontent.com/web-platform-tests/wpt/#{sha}/mimesniff/mime-types/resources/#{name}.json")
      File.binwrite(File.join(directory, "#{name}.json"), Net::HTTP.get(uri))
    end
    File.write(readme, File.read(readme).sub(/^SHA: \h{40}$/, "SHA: #{sha}"))
    puts "Vendored mimesniff data at #{sha}"
  end
end
