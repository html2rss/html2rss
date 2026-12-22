# frozen_string_literal: true

# Runs the web-platform-tests URL data (see WptUrlCases) through Html2rss::Url: a case with a base resolves via
# +from_relative+, the rest parse via +from_absolute+. Each must match the WHATWG expectation: the serialized
# href, or a parse failure. Known failures are listed in WptUrlCases and must still fail.
RSpec.describe Html2rss::Url do
  describe 'WHATWG URL conformance (web-platform-tests urltestdata)' do
    WptUrlCases.passing.each do |wpt|
      it "parses #{wpt['input'].inspect} against #{wpt['base'].inspect}" do
        expect(WptUrlCases.parsed_as_expected?(wpt)).to be(true)
      end
    end

    WptUrlCases.failing.each do |wpt|
      it "still diverges on #{wpt['input'].inspect} against #{wpt['base'].inspect}" do
        expect(WptUrlCases.parsed_as_expected?(wpt)).to be(false)
      end
    end

    WptUrlCases.web_successes.each do |wpt|
      it "reads host, port, path, query and fragment of #{wpt['input'].inspect} against #{wpt['base'].inspect}",
         :aggregate_failures do
        url = WptUrlCases.parse(wpt)

        expect([url.host, url.port, url.path, url.query.to_s, url.fragment.to_s])
          .to eq([wpt['hostname'], wpt['port'].empty? ? nil : wpt['port'].to_i, wpt['pathname'],
                  wpt['search'].delete_prefix('?'), wpt['hash'].delete_prefix('#')])
      end
    end

    WptUrlCases.web_failures.each do |wpt|
      it "rejects #{wpt['input'].inspect} against #{wpt['base'].inspect} because the parser does" do
        expect(WptUrlCases.failure_for(wpt).cause).to be_a(URI::Error)
      end
    end

    it 'lists only known failures that name a fixture case' do
      expect(WptUrlCases.failing.size).to eq(WptUrlCases::KNOWN_FAILURES.size)
    end
  end
end
