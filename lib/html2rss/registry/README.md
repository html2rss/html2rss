# registry.v1 bundle format


## Layout

```
{bundle}/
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
| `public_key_id` | Key id used to sign this manifest; must match a pinned public key for `:signed` trust. |
| `files` | Map of bundle-relative paths → lowercase hex SHA-256. Every path must stay under `configs/`; `..` segments are rejected. |

## Config identity

Every bundled YAML must declare explicit feed identity:

```yaml
registry:
  id: anthropic.com/news
  aliases: []   # optional previous ids after a rename
```


## Canonical manifest bytes

Signatures cover deterministic JSON bytes:

1. Deep-sort all object keys lexicographically (recursively).
2. Serialize with `JSON.generate` (compact, UTF-8, no trailing newline).

Implementations must sign and verify the same byte sequence. Pretty-printed `manifest.json` on disk may differ visually but must represent the same object.

## Local bundle (writable)

`Html2rss::Registry::LocalBundle.new(dir)` is the one writer of a local, unsigned registry.v1 bundle: `save(raw_config, id:, force:)`, `list`, `remove(id)`.

- Feeds live at `configs/<registry.id>.yml`; `manifest.json` (built only through `Manifest`) is the list of record. A save writes the config, then the manifest; a remove rewrites the manifest first. Writes are temp file plus rename. Removing the last feed deletes `manifest.json`.
- Manifest values are constants on the class: `REGISTRY_ID` and `PUBLIC_KEY_ID` (both `local`), and `version` stamped with `VERSION_FORMAT` (UTC `%Y%m%d%H%M%S%L`, sortable).
- The id is the explicit `id`, else the config's `registry.id`, else `FeedId.default(channel.url)` (host plus path). A collision raises `IdCollisionError` unless `force`. Caller-input errors (`InvalidIdError`, `IdCollisionError`, `UnknownIdError`, `InvalidFeedError`) are `Html2rss::InvalidOption`.
- The class takes an explicit directory and reads no environment. `Curation::LocalFeeds` resolves `HTML2RSS_REGISTRY_DIR` for the CLI, MCP and `Html2rss.feeds`/`remove`.
