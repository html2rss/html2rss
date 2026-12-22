# web-platform-tests URL data

`urltestdata.json` is copied unchanged from `url/resources/` of https://github.com/web-platform-tests/wpt (BSD 3-Clause).

SHA: c906cf5f8ade6273031783ab53cac6cf9e5584c2

Refresh: `bundle exec rake wpt:url` (re-fetches at the SHA above; `WPT_SHA=<sha>` re-pins and rewrites it).
Read by `spec/lib/html2rss/url_wpt_spec.rb`; known parser divergences are listed in `spec/support/wpt_url_cases.rb`.
