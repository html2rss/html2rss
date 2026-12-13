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
