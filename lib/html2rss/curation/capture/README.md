# Capture

`Html2rss.capture` (and CLI `html2rss capture`) analyzes a URL through the feed pipeline and produces a reusable config with **items selector + `enhance: true` only** — no title/url/description attribute-selector soup. At feed-build time, `enhance: true` fills missing article fields via `Selectors::ItemEnhancer` on each **matched list-card item node**.

## API

`Html2rss.capture` / `Curation::Capture.build` return `Curation::Capture::CaptureResult` — use `#yaml` or `#config`, not a bare Hash.

## When to use it

Point `capture` at a listing URL when you want a first-draft YAML config instead of hand-writing selectors. Treat the output as a draft: selector quality depends on page structure.

## Gem API

```ruby
result = Html2rss.capture('https://example.com/articles')

# result.config =>
# {
#   channel: { url: "...", title: "...", time_zone: "UTC" },
#   selectors: {
#     items: { selector: "div.post", enhance: true }
#   }
# }

File.write('my-feed.yml', result.yaml)
rss = Html2rss.apply(result.config)
```

`Html2rss.capture` and `Curation::Capture.build` both return a `CaptureResult` with YAML (`#yaml`, includes the schema modeline) and quality meta (`has_selectors`, `segment_strategy` (`:list`, `:cluster`, `:semantic`, `:hint`, `:default` or `:auto_source`), `admission_drops`, `selected_strategy`, `native_feed`, `candidates`, `dom_outline`).

`#dom_outline` is the `Curation::DomOutline` of the page (`{ selector:, count:, sample:, href: }` entries, the same shape `test` reports on zero items) when no items candidate was derived and the YAML fell back to the default selector (`segment_strategy` `:default`); otherwise it is empty. Use it to offer selector hints, then capture again with `items_selector`. A capture that extracts zero articles raises `NoItemsError` instead, whose `dom_outline` carries the same outline.

`#candidates` is ranked discovery evidence: `{ items:, title:, link:, published: }` arrays (best-first, deduplicated). Items entries are `{ selector:, enhance:, sample: }`; field entries are `{ selector:, sample: }`. `sample` stays on `#candidates` only — emitted YAML is still `items` + `enhance`. `#candidates[:candidates_by_item]` is additive: for each of the top 5 item candidates (same order as `items`) it holds `{ selector:, title:, link:, published: }`, where the field buckets are computed from that item candidate's own matched nodes (reusing the discovery evidence, no refetch). Use it when the top-level `title` / `link` / `published` (which describe the first item candidate only) do not match the item selector you choose. Its first entry equals the top-level buckets. Buckets may be empty when evidence is missing. The default `a[href]` YAML fallback is not listed as discovered evidence.

**Wire vs internal:** user-facing **`Html2rss.apply`** ships RSS from a config Hash. Pipeline internals **`Html2rss.feed` / `feed_result`** stay unchanged — use `apply` in CLI/MCP/docs examples, not `feed`.

### Options

```ruby
Html2rss.capture('https://example.com', strategy: :botasaurus)
Html2rss.capture('https://example.com', items_selector: '.article-card')
Html2rss.capture('https://example.com', strategy: :local_file, local_file_path: './page.html')
Html2rss.capture('https://example.com', max_redirects: 8, max_requests: 4)
Html2rss.capture('https://example.com', total_timeout_seconds: 20)
```

`total_timeout_seconds:` (positive Integer, default 30) bounds the **whole** request chain: the `:auto` fallback hops (`default` → `botasaurus`) share one budget, so the bound is not per hop. When it elapses, capture raises `RequestService::RequestTimedOut`. Use it to stay under a host's own request deadline.

`max_redirects:`, `max_requests:` and `total_timeout_seconds:` are written into the draft's `request:` section when the caller sets them (both selector and `auto_source` drafts), so `test` and `apply` fetch with the limits the capture needed. Defaults are never emitted; the rest of the runtime `request:` hash (e.g. `botasaurus`) stays out of the draft.

### Identity and directory metadata

Capture decides the feed identity up front, so a configs repo (`registry-build`), `FeedsDirectory#import` and `apply save` all read the same id. Every capture emits `registry.id` (`FeedsDirectory::FeedId.default(url)`: host plus path, lowercased, query dropped; omitted when the URL has no host or the default is unusable, e.g. dot segments like `/a/../b`) and, only when opted in (`directory: true`, `topics:` or `summary:`), `directory.title` (the channel title, else the id). `id:` overrides it and must match `REGISTRY_ID_FORMAT`, else `FeedsDirectory::InvalidId`. Two URLs that differ only by query string (`/list?page=2`, `/list`) share the default id, so pass `id:`; MCP guidance says so and `payload.registry_id` names the default.

`directory.topics` and `directory.summary` are opt-in: `directory: true` (CLI `--directory`) infers them, and passing `topics:` or `summary:` implies it. Unknown topics raise `InvalidOption`.

```ruby
Html2rss.capture('https://example.com/news', id: 'example.com/news-en', directory: true)
```

`strategy: :auto` uses the same AutoStrategy chain as scrape (`default` → `botasaurus`). When AutoStrategy selects a concrete strategy (or you pin one), Capture **stamps** `strategy:` into the emitted config so later `Html2rss.apply(config)` replays the same transport.

## CLI

```bash
html2rss capture https://example.com/articles
html2rss capture https://example.com --strategy botasaurus
html2rss capture https://example.com --max-redirects 8 --max-requests 4
html2rss capture https://example.com/articles > my-feed.yml
html2rss capture https://example.com --input ./page.html
html2rss capture https://example.com --explain   # quality JSON on stderr; YAML on stdout
```

## How it works

1. **Request** — `FeedPipeline` (AutoStrategy when `:auto`)
2. **Discover** — AutoSource extracts admitted articles
3. **Segment** — try SST Segmenter strategies `:list` → `:cluster` → `:semantic`
4. **Gate** — keep a derived items selector when ≥ `MIN_SELECTOR_MATCHES` (2) articles match. A segment's primary link matches an article per `Url#same_article?` (same path, host ignored, params differing only by ones a single side adds); shared-class selectors use only classes that are plain CSS identifiers (utility classes such as `md:p-4` are skipped).
5. **Compare** — evaluate the drafted selectors on the fetched page (no refetch) and count usable items: linked, with a title that passes the audit's junk and word-count rules ({AutoSource::Cleanup.title_reject_reason}). Selector items count once per URL. When auto-source's own articles number strictly more (a tie keeps the selectors), draft `auto_source` instead of `selectors` (only the request's own non-default settings such as `limit` and `max_pages`; `{}` otherwise) and set `segment_strategy: :auto_source` (`has_selectors` is false; the validated config fills the auto-source defaults). An `items_selector` hint is never replaced, and the comparison is skipped when `max_pages` made auto-source read more than one page (the selector draft reads only the first). A capture without `max_pages` reads page 1 only (it overrides auto-source's default second page), so the count and the comparison match the selector draft; the saved `auto_source` draft still gets the runtime default.
6. **Assemble** — `{ items: { selector:, enhance: } }` plus channel, or the auto_source draft above. HTML derivation misses fall back to `Selectors::DEFAULT_ITEMS_SELECTOR` (`segment_strategy: :default`) instead of omitting selectors.

## Constraints

- Selector quality depends on page structure; treat output as a first draft.
- When HTML derivation misses (no articles, no SST document, fewer than `MIN_SELECTOR_MATCHES` pairs), Capture emits the default items selector with `segment_strategy: :default`. `enhance` stays true unless the caller passes `enhance: false`. Non-HTML responses still omit selectors.
- Botasaurus hops need `BOTASAURUS_SCRAPER_URL`.

See also {Html2rss::AutoSource} for article discovery and {Html2rss::FeedPipeline} for the `:auto` request chain.
