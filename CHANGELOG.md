# Changelog

Release notes: https://github.com/html2rss/html2rss/releases

## Unreleased

### Security

- caller headers (config `headers`, Cookie, Authorization) stay with the configured URL's origin for the whole session, across redirects and follow-ups; other origins get only User-Agent, Accept, Accept-Language and Accept-Encoding. If an authenticated feed's URL redirects (`http://` → `https://`, apex → www), configure the final URL
- compressed responses are inflated within a size ceiling (`max_inflate_bytes`, 32 MiB); a body that declares an encoding but fails to inflate raises `MalformedResponse`
- with private networks disallowed, the network guard denies numeric and alternate-notation hosts (octal, hex, integer) without resolving them

### Features

- `registry.aliases` accept legacy feed names (`my_feed`, `heiseOnline`, `foo-bar.v2`; letters, digits, `.`, `_`, `-`, up to 128 characters, no slash) so migrated feeds keep their URLs; `registry.id` stays strict
- opt-in article-page enrichment (`enrich: { article_metadata: true }`): items missing `published_at`, author or image get those fields from their own page's JSON-LD and meta tags; `enriched`, `enrich_failed` and `enrich_skipped_cross_origin` appear in the status shown by `--explain`
- local feeds directory (`HTML2RSS_FEEDS_DIR`) for your own instance: `apply --save` keeps a feed (CLI `--save`/`--id`/`--force`, MCP `apply` with `save`, `Html2rss.apply(save: true)`); the new `feeds` and `remove ID` verbs (CLI, MCP tools, `Html2rss.feeds` / `Html2rss.remove`) list and delete saved feeds. A saved config hand-edited into invalid YAML or a non-mapping lists as invalid and can still be removed; errors name paths relative to the feeds directory only
- config keys `registry.id` and `registry.aliases` give a feed an explicit identity (ids and aliases use `[a-z0-9._/-]`); `FeedsDirectory#import` takes `directory.*` as optional, like `save`
- `CaptureResult#dom_outline` lists the page's repeated containers (`selector`, `count`, `sample`, `href`) when capture derives no items candidate and falls back to the default selector, so callers can offer selector hints (Ruby API only)
- `Html2rss.test` keeps the `dom_outline` of a `NoItemsError` execution failure on `Result#dom_outline` and `to_h` (MCP `test` `payload.dom_outline`)

### Bug Fixes

- `duplicate_urls` (the quality warning and the strict/apply failure reason) counts distinct same-page anchors (`page#a`, `page#b`) as separate URLs when every item on that page has one, so release-notes and warning-list feeds no longer warn; `/post` and `/post#comments` still collapse into one URL

### Changes

- `auto` skips the plain fetch for five minutes after it timed out with its full time budget for the same URL and request policy, and goes straight to Botasaurus when that is configured; the skipped hop appears in `strategy_attempts` as a `RequestTimedOut` with `skipped: recent_timeout` and logs `auto_fallback.skipped`. A scraper-unavailable or environment error on the hop after a skip lets the next run try the plain fetch again
- `capture` emits `registry.id` when a usable id can be derived (or `id` is passed) and emits `directory.*` (title, topics, summary) only when opted in (`directory: true`, `topics:` or `summary:`); saved feeds stay out of any catalog unless they carry `directory.*`. MCP contract version 9.
- `apply` with `save` returns the saved feed `id` and a `path` relative to the feeds directory, never an absolute server path. MCP contract version 9.
- **Breaking:** `PrivateNetworkDenied` now reports `Error#kind` `private_network` (was `blocked`) and `BotasaurusConnectionFailed` reports `scraper_unavailable` (was `connection`); `retryable?` is unchanged. Callers that branch on kind, and MCP `payload.kind`, `strategy_attempts[].error_kind` and `test` `payload.error_kind`, see the new values. MCP contract version 11.
- `html2rss://runtime` reports `feeds_directory_configured` instead of `registry_configured`. MCP contract version 12.
- **Breaking:** the `quality_report` metric and warning `items_without_url` is now `dropped_without_url`, and `QualityReport#items_without_url?` is now `#dropped_without_url?`. It counts selector matches dropped for having no URL (before the item limit), not rendered items, so it is not comparable to `item_count`. MCP contract version 13.

## [0.19.1](https://github.com/html2rss/html2rss/compare/v0.19.0...v0.19.1) (2026-05-01)

### Bug Fixes

- restore RubyGems release provenance ([#363](https://github.com/html2rss/html2rss/issues/363)) ([bdd7a93](https://github.com/html2rss/html2rss/commit/bdd7a93fab1930ee85420dc49c1cc56e3f175b6e))

## [0.19.0](https://github.com/html2rss/html2rss/compare/v0.18.0...v0.19.0) (2026-05-01)

### Features

- make strategy optional + default to `:auto` with fallback selection & raise on empty feed ([#358](https://github.com/html2rss/html2rss/issues/358)) ([416d000](https://github.com/html2rss/html2rss/commit/416d0006e6f8ee035c78d31ebca75f7364468a5f))
- **scraper:** let wordpress query paginated archives ([#352](https://github.com/html2rss/html2rss/issues/352)) ([c5bb745](https://github.com/html2rss/html2rss/commit/c5bb745756e2c267bf5b919961646b32e10209bc))
- **strategy:** add Botasaurus strategy ([#357](https://github.com/html2rss/html2rss/issues/357)) ([dec6eb6](https://github.com/html2rss/html2rss/commit/dec6eb621a31316c22109ecc9449eccf4383218c))

### Bug Fixes

- allow @ in channel URL paths while rejecting unsafe components ([#359](https://github.com/html2rss/html2rss/issues/359)) ([4f83ace](https://github.com/html2rss/html2rss/commit/4f83aced3a4f4c1abe07c0913c7d074fa826d7db))
- compact Rendering#to_html output ([#351](https://github.com/html2rss/html2rss/issues/351)) ([4a414ce](https://github.com/html2rss/html2rss/commit/4a414ce3f0652ca19d2b632a401042cfd00159a6))
