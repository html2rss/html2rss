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

`Html2rss::Registry::LocalBundle.new(dir)` is the one writer of a local, unsigned registry.v1 bundle. It reads no environment; `Curation::LocalFeeds` resolves `HTML2RSS_REGISTRY_DIR` for the CLI, MCP and `Html2rss.feeds`/`remove`.

Entry points:

- `save(raw_config, id:, force:, title:)` is the agent path. It derives the id (explicit `id`, else `registry.id`, else `FeedId.default(channel.url)`), defaults `directory.title` to the channel title, else `title` (the built feed's channel title from `apply`), else the id, serializes the config, and returns an `Entry`.
- `import(yaml_texts, force: true)` is the operator path. Each YAML text is stored byte for byte (its manifest digest is the digest of the source), needs its own `registry.id` and `directory.title` (nothing is derived or injected), and must not repeat an id within the set. The call returns the sorted ids. Walking files and directories stays with the caller.
- `list` and `remove(id)` read and shrink the bundle.

Both writers run the same config validation and validate everything before the first write. Nothing is written outside the bundle directory:

1. An exclusive `flock` on `<dir>/.lock` (created inside the bundle directory, never listed in the manifest) serializes writers.
2. Each config is written to a temp file beside its target and renamed over it.
3. `manifest.json` (built only through `Manifest`) is written last, the same way. The manifest is the commit point, but an IO error mid-write can leave force-overwritten configs with stale digests, plus unlisted new files, until the next successful write. A listed file deleted by hand is pruned from the manifest on the next write.
4. `remove` rewrites the manifest first, then deletes the file, so a crash leaves at most an unlisted file. Removing the last feed deletes `manifest.json` (registry.v1 requires a file).

One transient case remains: overwriting a listed feed (`force`, or `import`'s default) replaces the file before the manifest lands, so a concurrent verifying reader can see a digest mismatch until the manifest is written. Readers retry or keep their previous copy. There is no multi-file atomic swap, so the bundle directory may be a mount point or a symlink.

A corrupt `manifest.json` raises `Registry::ManifestError` on every call; delete `manifest.json` and save or import again to recover (the config files are untouched).

Manifest values are constants on the class: `REGISTRY_ID` and `PUBLIC_KEY_ID` (both `local`), and `version` stamped with `VERSION_FORMAT` (UTC `%Y%m%d%H%M%S%L`, sortable). Input errors (`InvalidIdError`, `IdCollisionError`, `UnknownIdError`, `InvalidFeedError`) are `Html2rss::InvalidOption`.
