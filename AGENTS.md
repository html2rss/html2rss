# AGENTS.md

Architecture and seam ownership map: `CONTEXT.md`.

Layering rule (core owns every capability; html2rss-web sits on top): [workspace AGENTS.md#layering](https://github.com/html2rss/workspace/blob/main/AGENTS.md#layering).

## Coding & Architecture Contracts

- Keep `lib/html2rss.rb` as the high-level orchestration entrypoint; do not add `lib/html2rss/README.md`.
- Target Ruby >= 3.3, plain Ruby only (never ActiveSupport), with `# frozen_string_literal: true` in every Ruby file.
- Keep methods <= 10 lines and single-purpose, but prefer direct code over tiny helper methods introduced only to satisfy RuboCop metrics.
- Document every public method with YARD tags (`@param`, `@return`).
- No metaprogramming or reflection in `lib/`, enforced by `Html2rss/NoMetaprogramming`. Never disable it inline; use the closed-set enum pattern (`ALL`, `private_class_method :new`, `self.[]`) and Data-block pattern (`X = Data.define(...)` then `class X ... end`).

## Error handling

- Raise only `Html2rss::Error` subclasses defined next to their owner (e.g. `Url::InvalidUrlError`, `Article::Enclosure::InvalidError`); never a class Ruby defines at boot (`ArgumentError`, `IOError`, `LoadError`, `Errno::*`, ...), a bare message string, or an alias of a core class.
- `InvalidOption` is for caller-supplied options; an object built from wrong parts raises its owner's `InvalidError < Html2rss::ContractError`.
- Never write to the console (`warn`, `puts`, `$stderr`, `$>`, `Warning.warn`, `display`, ... in `lib/`); log through `Html2rss::Log`.
- `Html2rss/LocalErrorClass` enforces the raise rule (raise/subclass/alias of a boot exception class, string raises) and `Html2rss/NoConsoleOutput` the console rule (CLI excluded); never disable them inline. Details: `CONTEXT.md` § Error handling.
- Rescue named classes only. Every broad rescue (`Html2rss::Error`, `StandardError`, `Exception`, bare) re-raises `Html2rss::ContractError` first; `Html2rss/ContractErrorReraise` enforces it, never disable it inline.

## Testing Contracts

- Do not define methods inside `*_spec.rb` files; use helpers or shared examples when needed.
- Never use `send(:method_name)` in specs.
- Property tests (`prop_check`, tag `:property`, generators in `spec/support/*_generators.rb`) live inside the existing `describe`. `PROP_RUNS` sets runs per property (default 100); a failure prints the `PROP_SEED` that replays it, and `make` pins `PROP_SEED` for CI.
- Tag multi-expectation examples with `:aggregate_failures` (`RSpec/MultipleExpectations`).
- **Mutation testing (not a `make ready` gate: wall time is too long):** after adding or substantially changing `lib/` code, run `make mutant SUBJECT='Html2rss::X#method'` (per class or method, never the whole tree) and kill or justify survivors before the PR. Add examples inside the existing `describe` for that method; a new per-method `describe` can shadow stronger specs under expression selection, so compare alive counts before and after. Use `MUTANT_JOBS=4` on an idle machine. Prefer deleting dead defensive code over testing it. Cheap-model hands may do this with a disjoint file list.

## Description & HTML Processing

- Preserve structural block newlines (`\n`, `\n\n`) and lists. Collapse horizontal whitespace only (`gsub(/[^\S\n]+/, ' ')`); never swap newlines for a text placeholder, because text that spells the placeholder would become a newline.
- Collapse consecutive wrapping whitespace (including line breaks) inside raw HTML text nodes to a single space.
- Exclude heading elements (`h1..h6`) and the selected read-more/permalink anchor (`a`) when extracting visible article description text.
- New junk title patterns require a fixture with expected **reason**; prefer fixing extractor title provenance when a reason keeps firing.

## Curation CLI / MCP

User/agent surfaces (CLI, MCP, `next_step`, contributor docs) share nine verbs (`inspect`, `recon`, `capture`, `validate`, `test`, `apply`, `scrape`, `feeds`, `remove`) plus batch variants (`batch_inspect`, `batch_recon`, `batch_scrape`). Canonical contract: `CONTEXT.md` § Frozen contract. Module guide: `lib/html2rss/mcp/README.md`. When verbs change, update `CONTEXT.md` § Frozen contract, this section, the verb list in `README.md`, and `lib/html2rss/mcp/README.md`.

- **Pages:** `max_pages` on `scrape`/`capture` is `auto_source.max_pages`, walked by `FeedPipeline#auto_source_articles` through `RequestSession#page_responses`; `limit` stays the one global cap.
- **Apply:** `Curation::Apply.call` / `Curation::Apply::Result` is the one result of the apply verb (feed, RSS, lazy `quality_report`, `empty?`); CLI and MCP render it. CLI `apply` exits 1 on zero items, MCP returns `isError`, `Html2rss.apply` returns the empty result without raising.
- **Feeds directory:** `FeedsDirectory` is the one owner of `apply` `save`, `feeds` and `remove` (ids, collisions, one locked in-place write (`import` for operator YAML), the unsigned registry.v1 manifest via `Registry::Manifest`, the `Entry` wire shape); CLI and MCP render its `Entry#to_h`; `Curation::LocalFeeds` only resolves `HTML2RSS_FEEDS_DIR`. Never compute digests or manifest bytes elsewhere.
- **Item rules:** item-level pipeline invariants live in `spec/integration/pipeline_path_invariants_spec.rb`; add a rule there, not in a per-path spec.
- **Agent loop:** MCP guidance may only name `payload.<field>` keys its own outcome carries, and `next_step` must reach `done` or `stop` (`spec/integration/mcp_agent_loop_spec.rb`); add a world to that table when adding a next step.
- **Reporter sites:** never put real reporter sites in specs, fixtures, commits or PR text; use `example.com`.
- **Enhance audit:** `selectors.items.enhance` enriches matched item nodes via `Selectors::ItemEnhancer` (`AutoSource::ArticleExtractor::Item`). `Curation::Test::EnhanceAudit` owns `quality_report.metrics.enhance_gains` and warn-only enhance warnings; `compare_enhance` on test is diagnostic only. Auto-source-only configs (no selectors) skip `enhance_gains`.
- **Default items selector:** `Selectors::DEFAULT_ITEMS_SELECTOR` expands to `Html::Navigator::MAIN_ANCHOR_SELECTOR` only for that spelling (or blank), applied by `Config.prepare_defaults` only when `selectors:` is present (`CONTEXT.md` § Default items selector).

CLI conventions (details: `CONTEXT.md` § Frozen contract):

- **Exit codes:** `0`/`1`/`2`/`3` as the contract defines them. A bad command line raises `UsageError`, never `Thor::Error`, so it exits 2.
- **One owner each:** `ErrorReporting.json_mode?` is the only JSON-mode test; `ErrorReporting::Start#start` alone prints the error object.
- **Destructive commands:** ask on a terminal; require `--yes` when stdin is not a TTY.
- **Help:** every command's `long_desc` has an `Examples:` block, and each example runs as written; `spec/lib/html2rss/cli_usage_spec.rb` parses them with Thor, so an unknown switch or extra argument fails.
- **Stdin:** no argument, `-- -`, or `--file /dev/stdin`; never a bare `-`, which Thor rejects.
- **Specs:** CLI behavior specs go through `CLI.start` (`spec/support/cli_run_helpers.rb`), the real parser, not direct method calls.

## Operating Checklist

- Run Ruby, Bundler, Rake, RuboCop, Reek, YARD, and RSpec via Make targets or `bundle exec`, with the Ruby from `.ruby-version` on PATH under any version manager (`make quick` for changed-file lint and targeted specs; `make ready` for pre-merge checks).
- CI job `agentnative` runs the pinned agentnative audit (`anc` v0.9.3) on the CLI and fails on any `fail` row (warnings are advisory); run it locally with `anc audit bin/html2rss --binary --repo .` (exit 2 means a fail).
- Agent worktrees: `make worktree NAME=<name> [BASE=<ref>]` creates `.claude/worktrees/<name>` on a new branch and points its `.bundle/config` at the main checkout's `vendor/bundle`.
- When changing config options in `lib/html2rss/selectors/config.rb` or `lib/html2rss/config/validator.rb`, update `lib/html2rss/config/schema.rb` (`Html2rss::Config::Schema`) and run `make schema` to sync `schema/html2rss-config.schema.json`.
- Catalog metadata on `directory` (`title`, `summary`, `topics`) is validated in `DirectoryConfig`. When changing rules, run `make schema` and coordinate `html2rss-configs` validation plus `Html2rss::Configs::Catalog`.
- Keep YARD lint clean without baseline/todo suppression files. `docs/` is generated YARD HTML only (`make docs` / `make clean`); never commit source markdown there.
- `CHANGELOG.md` is the 0.19.x archive; release notes are GitHub Releases (release-drafter).
- Docs: a change to a user-facing surface (config keys or defaults, env vars or flags, CLI/MCP verbs, feed output, user-visible error kinds, operator signals such as logs, health, metrics) updates its page on https://html2rss.github.io in a linked docs PR. The README is an entry point: keep only what a reader needs before a first run or first PR; depth lives on the docs site. Rule owner: html2rss/workspace AGENTS.md.
- Keep living module guides at `lib/html2rss/{auto_source,capture,feed_pipeline,mcp,selectors}/README.md`, wired via `{include:file:lib/.../README.md}` on the owning class. Never add them to `.yardopts --files` (all `README.md` extra files emit `file.README.html` and clobber the gem README).
- Zeitwerk ignores `.md`. `lib/html2rss/curation/capture.rb` owns the class; `lib/html2rss/curation/capture/` holds `README.md` and `selector_candidates.rb` (no nested `capture.rb`).

## Agent Efficiency

- Subagent briefs: name exact files, one command, and a stop condition; point to this file instead of restating its rules. Keep parallel agents on disjoint files. Skip read-only surveys when one `grep` answers it.
- Model fit: mechanical edits (e.g. `module_function` conversions) on a small model; reserve the strongest for design/boundary audits.
- Cap output: pipe mutant/RSpec runs through `tail -n 40` or `grep -E 'survivor|alive|failures'`, or write the full log to scratch and read only the summary. Prefer `make quick`/targeted specs; use `--no-fail-fast` only for full runs.
- Start a fresh session (or `/compact` with a focus hint) between unrelated tasks; context re-reads dominate cost.

## Release

- After merging a PR to `master` or when shipping, ask whether to bump and which version unless already specified; never invent the version.
- Dispatch `.github/workflows/bump-version.yml` on `master` only after the user names an explicit semver: `gh workflow run bump-version.yml --ref master -f version=X.Y.Z`. The workflow accepts only that version.
- Wait for the workflow run to bump `lib/html2rss/version.rb`, regenerate the config schema, and open `release/vX.Y.Z` (`chore(release): bump version to vX.Y.Z`).
- Merge `release/vX.Y.Z` (squash or rebase only; merge commits are disabled on `master`) only when asked and after Ruby 3.3, Ruby 3.4, Ruby 4.0, Ruby 4.1, and lint are green.
- Stop after that merge. Publish the draft release (`.github/workflows/release_gem.yml`) only when asked.
