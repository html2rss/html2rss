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

- `save(raw_config, id:, force:)` is the agent path. It derives the id (explicit `id`, else `registry.id`, else `FeedId.default(channel.url)`), defaults `directory.title` to the channel title, serializes the config, and returns an `Entry`.
- `import(yaml_texts, force: true)` is the operator path. Each YAML text is stored byte for byte (its manifest digest is the digest of the source), needs its own `registry.id` and `directory.title` (nothing is derived or injected), and must not repeat an id within the set. The call returns the sorted ids. Walking files and directories stays with the caller.
- `list` and `remove(id)` read and shrink the bundle.

Both writers run the same config validation, are all-or-nothing, and go through one transaction (`LocalBundle::Swap`):

1. An exclusive `flock` on the sibling lock file `<dir>.lock` (left in place) serializes writers.
2. Under the lock, leftovers of a crashed run (`<dir>.staging-*`, `<dir>.old-*`) are removed; a bundle directory that is missing while an `.old-*` copy exists is restored from it first.
3. The change is made on a staged copy `<dir>.staging-<pid>` (configs, then `manifest.json` built by `Manifest`), then swapped in with two renames. A concurrent reader sees the old bundle or the new one, never a manifest whose digests disagree with its files. A failure before the swap leaves the live directory untouched.

The swap renames the bundle directory itself, so it fails on a mount point (`EBUSY`) or across filesystems (`EXDEV`) with `LocalBundle::UnswappableDirectoryError`: mount the parent directory, not the bundle directory. Removing the last feed deletes `manifest.json` (registry.v1 requires a file).

Manifest values are constants on the class: `REGISTRY_ID` and `PUBLIC_KEY_ID` (both `local`), and `version` stamped with `VERSION_FORMAT` (UTC `%Y%m%d%H%M%S%L`, sortable). Input errors (`InvalidIdError`, `IdCollisionError`, `UnknownIdError`, `InvalidFeedError`, `UnswappableDirectoryError`) are `Html2rss::InvalidOption`.
