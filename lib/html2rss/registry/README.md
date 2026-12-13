# registry.v1 bundle format


## Layout

```
{feeds directory}/
  manifest.json
  configs/
    **/*.yml
```

- **manifest.json** — index of every config file and its SHA-256 digest.
- **configs/** — feed YAML files validated by `Html2rss::Config::Validator`.

Feed ids come from each config's declared `registry.id` (not the filesystem path).

## manifest.json

```json
{
  "format": "registry.v1",
  "registry_id": "official",
  "version": "2026.08.22",
  "public_key_id": "html2rss:registry:2026",
  "files": {
    "configs/anthropic.com/news.yml": "abc123…"
  }
}
```

| Field | Description |
| --- | --- |
| `format` | Must be `registry.v1`. |
| `registry_id` | Stable registry identifier (`official`, operator-defined). |
| `version` | Publisher version string (release tag, date, semver). |
| `public_key_id` | Key id recorded in the manifest (`local` for an unsigned feeds directory). |
| `files` | Map of bundle-relative paths → lowercase hex SHA-256. Every path must stay under `configs/`; `..` segments are rejected. |

## Config identity

Every bundled YAML must declare explicit feed identity:

```yaml
registry:
  id: anthropic.com/news
  aliases: []   # optional previous ids after a rename
```

Ids use `[a-z0-9._/-]`; no segment may be empty or dot-only, end in `.yml`, or contain `.tmp-`. Aliases are URL names only, never paths: `[A-Za-z0-9][A-Za-z0-9._-]*`, at most 128 characters, so legacy names such as `my_feed` or `heiseOnline` stay valid; an alias may not equal the id or repeat.

## Feeds directory (writable)

`Html2rss::FeedsDirectory.new(dir)` is the one writer of a local, unsigned registry.v1 layout (the feeds directory). It reads no environment; `Curation::LocalFeeds` resolves `HTML2RSS_REGISTRY_DIR` for the CLI, MCP and `Html2rss.feeds`/`remove`.

Entry points:

- `save(raw_config, id:, force:, directory:)` is the agent path. It derives the id (explicit `id`, else `registry.id`, else `FeedId.default(channel.url)`), serializes the config, and returns an `Entry`. `directory.*` (catalog metadata) is written only when the config carries it or `directory:` supplies it, so a saved feed stays private by default.
- `import(yaml_texts, force: false)` is the operator path. Each YAML text is stored byte for byte (its manifest digest is the digest of the source), needs its own `registry.id` (nothing is derived or injected; `directory.*` is optional, as for `save`), and must not repeat an id within the set. The call returns the sorted ids. Walking files and directories stays with the caller.
- `list` and `remove(id)` read and shrink the feeds directory.

Both writers run the same config validation and validate everything before the first write, including that no target path is an existing directory or sits below an existing file. The manifest `version` is the UTC millisecond clock, or one more than the previous version when the clock has not moved past it. Nothing is written outside the feeds directory:

1. An exclusive `flock` on `<dir>/.lock` (created inside the feeds directory, never listed in the manifest) serializes writers.
2. Each config is written to a temp file beside its target and renamed over it.
3. `manifest.json` (built only through `Manifest`) is written last, the same way. The manifest is the commit point, but an IO error mid-write can leave force-overwritten configs with stale digests, plus unlisted new files, until the next successful write. A listed file deleted by hand is pruned from the manifest on the next write.
4. `remove` rewrites the manifest first, then deletes the file, so a crash leaves at most an unlisted file. Removing the last feed deletes `manifest.json` (registry.v1 requires a file).

One transient case remains: overwriting a listed feed (`force: true`) replaces the file before the manifest lands, so a concurrent verifying reader can see a digest mismatch until the manifest is written. Readers retry or keep their previous copy. There is no multi-file atomic swap, so the feeds directory may be a mount point or a symlink.

A corrupt `manifest.json` raises `Registry::ManifestError` on every call; delete `manifest.json` and save or import again to recover (the config files are untouched).

Manifest values are constants on the class: `REGISTRY_ID` and `PUBLIC_KEY_ID` (both `local`), and `version` stamped with `VERSION_FORMAT` (UTC `%Y%m%d%H%M%S%L`, sortable). Input errors (`InvalidIdError`, `IdCollisionError`, `UnknownIdError`, `InvalidFeedError`) are `Html2rss::InvalidOption`.
