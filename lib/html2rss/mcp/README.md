# MCP — curation wire surface

MCP exposes the same nine user-facing verbs as the CLI and gem facades. Full contract and ownership: `CONTEXT.md` § Frozen contract. Contributor law: `AGENTS.md` § Curation CLI / MCP.

## Verb table

| Verb     | MCP tool   | Job                                                          |
| -------- | ---------- | ------------------------------------------------------------ |
| inspect  | `inspect`  | `Curation::Inspect` (final URL, status, alternates, surface)         |
| recon    | `recon`    | Verdict + native_feed preference                             |
| capture  | `capture`  | YAML draft config                                            |
| validate | `validate` | Schema only                                                  |
| test     | `test`     | Schema + live extraction                                     |
| apply    | `apply`    | Ship RSS from config (`Curation::Apply::Result`; zero items = isError) |
| scrape   | `scrape`   | Articles now (one-shot)                                      |
| feeds    | `feeds`    | List saved feeds (`FeedsDirectory`, a local feeds directory for your own instance, not for html2rss-configs contributions; needs `HTML2RSS_FEEDS_DIR`) |
| remove   | `remove`   | Remove a saved feed by id from that feeds directory             |

Batch: `batch_inspect`, `batch_recon`, `batch_scrape`.

**Golden path:** optional inspect → recon → capture → test → apply. Side door: validate. One-shot: scrape.

## Decision tree

1. **Articles now (no saved config)?** → `scrape` (or `batch_scrape` for multiple URLs). `strategy: "auto"` runs default (HTTPX) → Botasaurus; do not retry with explicit `default` after `auto`.
2. **Reusable feed YAML?** → `capture` → `test` → `apply`. `capture` returns YAML in `payload.yaml` with `registry.id` (also `payload.registry_id`), so every destination shares one feed id; pass `id` to override, and when the URL has a query string (the default id drops it) guidance says so. `directory.*` is emitted only when opted in: `directory: true` adds `directory.title`, `directory.topics` and `directory.summary` for html2rss-configs (a saved feed without it stays out of any catalog). Strive `enhance: true` (false only when chrome leaks). `test` runs schema + live extraction; optional `compare_enhance` compares enhance off vs on (`enhance_compare.delta`: non-empty keys added, descriptions gained that differ from the title, `guids_changed`, `items_added`). `apply` is the ship gate (`isError` on zero items); its `url` argument is optional and only fills `channel.url` when the config has none (neither: `validate` envelope). Both `test` and `apply` carry `quality_report.rating` (`ok` or `poor`) with `rating_reasons`, for pure auto-source configs only (a config with `selectors`, even beside `auto_source`, is not rated; treat a missing `rating` as not rated) (`sparse`: fewer than 5 items; `undated_short_titles`: most items undated and short or thin titles); it is a rating, not a gate. Both may include `quality_report.enhance_gains` when `selectors.items.enhance` is true. When enhance supplied no title, url or published_at, the enhance warnings (`enhance_no_op`, `enhance_category_only_description`, `enhance_image_only_description`) come with `quality_report.suggestions`, keyed by warning code, each value a list of fixes `[{ patch: { selectors: { items: { enhance: false } } }, summary: }]`; deep-merge `patch` into the config and re-run `test` to confirm the warning cleared. `dropped_without_url` and `duplicate_urls` (a `selectors.url` patch), `short_titles`, `low_word_count` and `run_together_titles` (a `selectors.title` patch from a heading) get a fix only when re-extracting the fetched page with the patch applied clears the warning while every item keeps its URL (for `duplicate_urls`, every item's new URL is its headline's link; and, for titles, every title is present and no more repeated); without that evidence they carry none. A suggestion never removes keys; when selectors read junk, `capture`'s `auto_source` fallback covers that. Other warnings carry no suggestion, and the key is absent when none applies.
3. **Weak scrape/capture or recon?** → `inspect` (or `batch_inspect`). When alternates warrant it, follow `next_step` to `recon`.
4. **Config already in hand?** → `validate` (schema only) → `test` → `apply`.
   - `validate` failures return `payload.issues` (array of `{ path, code, message, expected, actual }`) — not a nested `errors` hash.
   - `test` schema failures surface the same shape under `payload.validation_issues`.
   - `test` execution failures (`failure_kind` `execution`) also carry `payload.error_kind`, the `Html2rss::ErrorKind` of the error the run hit; it is absent on success and on schema failures.

`scrape` and `capture` accept `max_pages`, the rel=next pages read, first included. `scrape` defaults to 2: page 2 is read only when page 1 yields fewer items than `limit`, and `max_pages: 1` turns it off. `capture` reads page 1 only unless `max_pages` is given. `limit` still caps the total. `batch_scrape` does not take it. `scrape` and each successful `batch_scrape` row carry `scrape_url` (the page the items were extracted from) and, only when entry resolution swapped the requested URL for a better page or feed (or kept it because every better page lay outside the requested section: `reason: no_in_scope_winner`, `out_of_scope_skipped`), `entry_resolution` (`applied`, `probe_count`, `reason`, `winner_score`). Optional `resolution_scope` (`section` default, `site`) on `scrape` and `batch_scrape` widens how far resolution may leave the requested URL. Compare `scrape_url` to the requested URL.

When `test` renders zero items on an HTML page or fails with a `NoItemsError` (`error_kind` `empty`), or `scrape` and `capture` fail with an empty extraction (error payload), `payload.dom_outline` lists the page's repeated containers (`selector`, `count`, `sample`, optional `href`; at most 20 entries, 4 KB, 80-character snippets), so the selector can be derived without fetching the page. Non-empty results carry no outline. A successful capture that derived no items candidate exposes the outline only on the Ruby `CaptureResult#dom_outline`, not on the MCP `capture` payload. `Curation::DomOutline` owns it.

Prefer `capture` for durable configs; `scrape` / `batch_scrape` for one-shot extraction. Follow envelope `next_step` and `guidance`; do not parse scrape text as a raw item array.

## Envelope

Every tool result is one JSON object (text body and `structuredContent`):

| Field       | Role                                                         |
| ----------- | ------------------------------------------------------------ |
| `ok`        | Success vs schema/ship failure                               |
| `next_step` | Bare verb name or `done` / `read_runtime` / `stop`           |
| `guidance`  | Agent instruction (from `Outcome::Playbook`)                 |
| `payload`   | Tool-specific data (`yaml`, `rss`, `items`, recon fields, …) |
| `cache`     | Optional: `{ hits, max_age_seconds }` when cached pages fed the result |

`Contract.response` builds the wire body; `Outcome` owns `next_step` policy.

Error envelopes (`ok: false`) carry `payload.class`, `payload.kind` (the closed `Html2rss::ErrorKind` name to branch on; absent for internal bugs), `payload.message`, `payload.url` (single-URL tools only) and the error's sparse `diagnostics` (`strategy_attempts`, `request_id`, `timeout_phase`, `surface_category`, `entry_url` for an entry-status error, ...) when present; never `final_url` or `status`. `next_step` is `stop` (do not call `inspect` again) only for empty extractions no strategy can read (`unsupported_surface`, `high_entropy_surface`) or where Botasaurus already ran (an attempt that failed with kind `scraper_unavailable` never fetched the page, so it does not count), internal bugs (non-`Html2rss::Error`) and the deterministic rejections of `FeedPipeline::AutoStrategy::NON_RETRYABLE_ERRORS` that are not `ConfigError`s. Repairable input errors are never `stop`: `validate` for every `ConfigError` (a bad config, selector, URL or tool argument, including `UnknownStrategy` and `UnsupportedUrlScheme`; the guidance says `payload.message` names the offending key or value, and only `UnsupportedUrlScheme` adds the `payload.retry_url` hint; a tool that takes no config is told to fix the input and call that tool again), for a `RequestBudgetExceeded` (its guidance says to raise `max_requests`) and for MCP argument errors, which name the called tool the same way; `read_runtime` for `kind` `environment`, a corrupt feeds `manifest.json` (`Registry::InvalidManifest`), and for `kind` `scraper_unavailable` (the Botasaurus service behind `BOTASAURUS_SCRAPER_URL` is unreachable, so the site was not contacted: start the service, then retry the same call; the URL is never printed, and the guidance never sends the agent to `inspect`); `inspect` for everything else, except that an error never names the tool that just failed (that is `stop`) (timeouts, connection failures, blocked surface, empty extraction, other `Html2rss::Error`).

A selector entry that is not a Hash (`selectors.url: 'a[href]'`) is a validation issue at its own key path (`selectors.url`, "must be a hash of selector options"), so `validate` and `test` answer with `next_step: validate` and the path in `payload.issues`, never a bare `ArgumentError`.

Missing or schema-breaking tool arguments (any tool) come back as the same error envelope with `next_step: validate`, built by `Server::ArgumentGate` before the SDK's plain-text rejection; the published input schemas are unchanged.

### `next_step` decisions

`Outcome` owns every row; guidance is always `Playbook.guidance(next_step, reason)` (the step's copy plus why it was chosen) and names `payload.<field>` only for fields that outcome carries (`spec/integration/mcp_agent_loop_spec.rb`).

| Result                                                                                | `next_step`    |
| ------------------------------------------------------------------------------------- | -------------- |
| scrape with items                                                                     | `done`         |
| scrape empty, auto/botasaurus run with Botasaurus configured                          | `stop`         |
| scrape empty otherwise                                                                | `inspect`      |
| inspect with alternates                                                               | `recon`        |
| inspect with articles                                                                 | `capture`      |
| inspect, response not HTML (PDF, image) or surface unreadable                         | `stop`         |
| inspect, JS shell or blocked page, Botasaurus not yet run and configured              | `scrape`       |
| inspect, JS shell or blocked page, Botasaurus unset                                   | `read_runtime` |
| inspect, JS shell or blocked page, Botasaurus already ran                             | `stop`         |
| inspect, static empty page                                                            | `capture`      |
| capture with native feed                                                              | `done`         |
| capture with articles and selectors                                                   | `test`         |
| capture with articles, no selectors                                                   | `scrape`       |
| capture with no articles                                                              | `stop`         |
| test success                                                                          | `apply`        |
| test failed on schema, `min_items`, quality or an empty extraction                    | `validate` (revise the config) |
| test failed on an empty extraction (`NoItemsError`), even an unreadable surface or one Botasaurus already ran | `validate` here, though the error path gives `stop` for those |
| test failed on a raised error                                                         | the step `Outcome.from_error` gives that error: transport failures (timeout, blocked, connection, upstream status) `inspect`, `scraper_unavailable` / `environment` `read_runtime`, a `ConfigError` `validate`, deterministic rejections `stop` |
| apply with rendered items / none                                                      | `done` / `validate` (revise the selectors, then test) |
| feeds, remove, apply `save` success / error (collision, invalid or unknown id) / unset directory or corrupt manifest | `done` / `validate` / `read_runtime` |

Every guidance that routes to `validate` after a failure contains the revision cap: after two failed revisions, capture again or report. The cap is advisory; the server is stateless and does not count revisions.

Apply with `save` succeeds with `payload.saved` (the feed `id` and its `path` relative to the feeds directory, never an absolute server path) and one-sentence guidance. Saved configs are stored verbatim, including any `headers` (which can hold credentials), so keep the feeds directory private. Feeds directory errors carry their own fix instead of the generic stop guidance: collision (`id` or `force: true`), invalid id (the `registry.id` format), unknown id (call `feeds`), corrupt `manifest.json` (delete it, then save or import again), unset directory (set `HTML2RSS_FEEDS_DIR`; on `apply` also retry without `save`).

Batch rows: a row whose URL raised (any batch verb) carries the single-URL error fields (`class`, `message`, sparse diagnostics) and `next_step`, built by `Outcome.from_error` as if a single call to that verb had raised; other `batch_inspect` and `batch_recon` rows carry the `next_step` a single call would give. The top level stays `done` when any URL succeeded (guidance counts the failures), and keeps the verb's own step when none did.

## Ownership

| Concern                                       | Owner                                            |
| --------------------------------------------- | ------------------------------------------------ |
| Tool schemas, titles, strategy enum           | `MCP::Contract`                                  |
| Catalog fingerprint + `mcp_contract_version` | `MCP::Contract` (+ `Runtime.snapshot` wire)      |
| Envelope factories, `next_step` routing       | `MCP::Outcome`                                   |
| Runtime instructions, guidance, prompt bodies | `Outcome::Playbook` (SSOT — `Server` delegates)  |
| Diagnostic fetch + assess                     | `Inspect`                         |
| Curation verdict                              | `Recon`                                          |
| Capture YAML product                          | `Curation::Capture::CaptureResult#yaml`                    |
| Batch concurrency                             | `Curation::Batch.map` (Thread pool; preserves input order) |

Do not duplicate playbook prose in `server.rb`.

## Resources

| URI                     | Description                                                |
| ----------------------- | ---------------------------------------------------------- |
| `html2rss://schema`     | Full JSON Schema for feed configurations                   |
| `html2rss://extractors` | Registered extractor names                                 |
| `html2rss://strategies` | Published MCP strategies (`auto`, `default`, `httpx`, `botasaurus`) |
| `html2rss://runtime`    | `version`, `mcp_contract_version`, `catalog_fingerprint`, `tools`, `botasaurus_configured`, `feeds_directory_configured` (boolean, never the path), `private_networks_allowed`, `response_cache_ttl` (never the scraper URL). Fingerprint covers tool names and required keys; bump `mcp_contract_version` for envelope semantics. |

## Prompts

| Name                  | Description                                                  |
| --------------------- | ------------------------------------------------------------ |
| `scrape-webpage`      | One `scrape` call; `inspect` only if weak or recon needed    |
| `capture-feed-config` | Capture YAML → test → apply; `directory: true` for catalog feeds; strive enhance |

## Response cache

The MCP process is long-lived, so an agent iterating `inspect → capture → validate → test` on one URL should not refetch it. `RequestService::ResponseCache` is installed at server start, **on by default with a 300s TTL**. Set `HTML2RSS_RESPONSE_CACHE_TTL=<seconds>` to change it, or `0` / `off` / `false` to disable; an unusable value logs a warning and uses the default.

- Only initial 2xx fetches are cached, keyed by a digest of URL, strategy, headers, request options, and policy limits. Follow-ups and block pages always hit the network.
- Memory is bounded: at most 32 entries and 32 MiB of bodies, oldest evicted first.
- When a result was built from cached pages, the envelope carries `cache: { hits, max_age_seconds }`; absent means everything was fetched live. Wait out the TTL or restart with the cache off to force a refetch.
- `html2rss://runtime` publishes `response_cache_ttl` (`null` when off).

The one-shot CLI has no use for it; use `capture` or `--input -` for offline iteration.

## Strategy note

`scrape` / `capture` with `strategy: "auto"` run the full AutoStrategy chain. `inspect` maps `auto` to default (HTTPX) for cheap diagnostics; pin `botasaurus` when you need browser rendering for inspect.

## Inspect redirects

`payload.final_url` is the post-redirect landing URL. When it differs from the URL you passed and `status` is 4xx, inspect still followed redirects — retry on `final_url` or pass the site's canonical hostname (often `www`). Cross-host redirects set `Host` per hop; html2rss does not pin the entry hostname. See [`page_probe/README.md`](../page_probe/README.md).
