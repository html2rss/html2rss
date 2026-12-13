# FeedPipeline — `auto` request strategy

`:auto` is the default request plan for feed builds (`Html2rss.scrape`, Capture, and MCP `scrape` / `capture`). `FeedPipeline::StrategyPlan` resolves it; `FeedPipeline::AutoStrategy` executes `AutoStrategy::CHAIN`.

Use `:auto` when you want `default` (HTTPX) first and a browser-backed hop only if that fetch fails or yields zero items. Pin a concrete strategy (`default`, `botasaurus`, `local_file`) when you need a single transport.

## Chain

`AutoStrategy::CHAIN` is:

1. **Default (HTTPX)** — plain HTTP (faster, cheaper).
2. **Botasaurus** — attempted when default raises a retryable error (for example `BlockedSurfaceDetected` or timeout) or extracts zero feed items.

Before escalating default → Botasaurus on a **weak** auto-source extract (empty / below floor / high-entropy / app-shell / unsupported — not blocked), `AutoSource::EntryResolution` may probe up to five same-origin listing or native-feed candidates and rewrite the effective scrape URL via {ScrapeTarget}. Botasaurus then uses the resolved URL. Direct RSS/Atom/RDF entry URLs are parsed via `Syndication::Parser` without HTML AutoSource.

There is no Browserless / Puppeteer-in-gem tier. Pin `botasaurus` when you want browser rendering without default first. Botasaurus needs `BOTASAURUS_SCRAPER_URL`.

## Surfaces

| Surface                                  | `:auto` behavior                                                                                                                   |
| ---------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| Gem / CLI `apply`, MCP `scrape`, Capture | Full AutoStrategy chain (`default` → `botasaurus`)                                                                                 |
| MCP `inspect`                            | Cheap diagnostic: `StrategyPlan.concrete_for_diagnostic` maps `auto` to default (pin `botasaurus` when you need browser rendering) |

## Retry vs abort

These typically hop to the next chain member (among other `StandardError`s `AutoStrategy` rescues):

- `Html2rss::RequestService::BlockedSurfaceDetected`
- `Html2rss::RequestService::RequestTimedOut`
- HTTPX connection / timeout errors
- Empty extraction results when a later chain member may succeed

These abort immediately (`AutoStrategy::NON_RETRYABLE_ERRORS`): unknown strategy, invalid URL, unsupported scheme, budget exceeded, private network denied, cross-origin follow-up denied, response too large, deterministic entry HTTP status (400, 404, 410, 422, 451: raised before extraction and entry resolution, in the single-strategy path too). `RequestService.check_entry_status!` owns that gate; it also raises `BlockedSurfaceDetected` (with the status in diagnostics) for an entry 401, 403 or 429, which `:auto` treats as transient and may retry with Botasaurus.

Retries share the feed's request/session policy. Pin a concrete strategy when you need a single-hop budget profile.

`AutoStrategy` owns the entry-resolution attempt: it hands `AutoSource::EntryResolution.call` the request slots left minus the initial fetch a later strategy needs, records the returned diagnostic, and extracts the winning probe's response without fetching it again. The resolved page's own scraper follow-ups draw on the same budget, so on a zero-item retry they can still spend the slot reserved for the next strategy.

### Terminal transport outcome

A hop that returns zero items does **not** erase an earlier terminal transport failure (`RequestTimedOut`, `BlockedSurfaceDetected`, or `ConnectionFailed`). `MalformedResponse` (the site redirected to an unparseable URL or sent a corrupt body) is neither non-retryable nor terminal: the chain falls back, and a fallback that then extracts zero items raises `NoItemsError`, not `MalformedResponse`. `AutoStrategy` remembers that error across later hops and, when no later hop yields items, re-raises it with `attempts` attached. A later hop that extracts items still succeeds. Two zero-item hops with no terminal transport error still raise `NoItemsError`. True empty stays the web policy already in force: listing `EXTRACTION_EMPTY` is cacheable; `app_shell` and `high_entropy_surface` are not. `html2rss-web` `ErrorClassifier` maps the raised error to HTTP/cache policy; it does not invent a second cache rule for empty extraction.

### Recent plain-fetch timeouts

When the default hop's entry fetch raises `RequestTimedOut` after starting with its full time ceiling (`Policy#attempt_timeout_seconds`, connect plus read), `AutoStrategy::TimeoutMemo` remembers it for five minutes. The memo is process-local, bounded and thread-safe. Its key is the scrape URL plus the policy's `cache_key` and attempt ceiling, never the host. A timeout cut short by a tight run budget, a follow-up timeout and a Botasaurus timeout are not remembered.

A later `:auto` run for the same key skips the default hop and goes straight to the next one, but only while a later hop exists and `BOTASAURUS_SCRAPER_URL` is set. The skipped hop spends no request slot. It is recorded in `attempts` as a fresh `RequestTimedOut` (`error_kind: :timeout`) with `skipped: :recent_timeout`, so a run that then fails still re-raises `RequestTimedOut`, and it logs `auto_fallback.skipped`. When the hop after a skip fails with `scraper_unavailable` or `environment`, the entry is dropped and the next run tries the plain fetch again. Explicit strategies never read the memo.

## Success signals

- `Html2rss::RequestService::Response` includes transport metadata for the strategy that produced it.
- `Html2rss::Status` records selected strategy and attempt tallies for MCP envelope payload / CLI `--explain`.
- Hops to the next strategy log at info/warn (`AutoStrategy`).

See also {Html2rss::AutoSource} for article scraping (a different pipeline) and {Html2rss::Curation::Capture} for durable configs that stamp the selected strategy.

## Item exclusion

`selectors.items.exclude` is a CSS selector: `Selectors#selected_items` drops an item node that matches it or contains a match. Top-level `filters.exclude` (`field` title or url, `contains`) is owned by `Config::Filters#exclude?` and applied once in `FeedPipeline#collect_articles`, on every path, before dedup and the item limit. It matches the extracted title and url, before enrichment and tracking-parameter removal. Excluded items are not dedup drops: they are tallied in `admission_drops` (`excluded_by_selector`, `excluded_by_filter`) and reported as `quality_report.metrics.excluded_items` by `test` and `apply`. `items.exclude` must be valid CSS; the validator rejects it otherwise.
