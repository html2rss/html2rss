<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://html2rss.github.io/brand/wordmark-on-dark.svg">
  <img alt="html2rss" src="https://html2rss.github.io/brand/wordmark-on-light.svg" height="48">
</picture>

[![Gem Version](https://badge.fury.io/rb/html2rss.svg)](http://rubygems.org/gems/html2rss) [![Yard Docs](http://img.shields.io/badge/yard-docs-blue.svg)](https://www.rubydoc.info/gems/html2rss) ![Retro Badge: valid RSS](https://validator.w3.org/feed/images/valid-rss-rogers.png) [![CI](https://github.com/html2rss/html2rss/workflows/lint%20and%20test/badge.svg)](https://github.com/html2rss/html2rss/actions)

`html2rss` is the Ruby gem behind [html2rss-web](https://github.com/html2rss/html2rss-web): it turns web pages into RSS 2.0 and JSON Feed 1.1.

- Paste a page URL, get a feed. No selectors to write.
- Reads pages in 29 languages and in legacy encodings such as Shift_JIS, GBK, Big5 and Windows-125x.
- Turns podcast and media pages into feeds with audio and video enclosures.
- Switches to a real browser when a page blocks plain requests or comes back empty.
- Writes RSS or JSON Feed; html2rss-web serves them from your own instance.

If auto-source misses a page, Customize fixes it; YAML configs are the escape hatch.
[See what html2rss handles](https://html2rss.github.io/#what-it-handles)

## Who it is for

- **You want feeds from your own instance:** run [html2rss-web](https://github.com/html2rss/html2rss-web) with Docker. It is the first stop; you do not need this gem.
- **You use an AI agent (MCP):** start `html2rss mcp` from this gem.
- **You write Ruby or shell scripts:** use the gem's CLI and API below.

## Quick start

```bash
gem install html2rss
html2rss scrape https://example.com/news
html2rss scrape https://example.com/news --format jsonfeed
```

`scrape` uses auto-source: no selectors, and a real browser as fallback when `BOTASAURUS_SCRAPER_URL` points to a running [scrape API](https://html2rss.github.io/ruby-gem/reference/strategy). To keep a feed as a config, run `html2rss capture https://example.com/news --write feed.yml`, then `html2rss test feed.yml` and `html2rss apply feed.yml`.

The CLI and the MCP server (`html2rss mcp`) share nine verbs: `inspect`, `recon`, `capture`, `validate`, `test`, `apply`, `scrape`, `feeds`, `remove`. MCP adds the batch variants `batch_inspect`, `batch_recon` and `batch_scrape`. `html2rss --help` lists the options.

## Documentation

- [Ruby gem documentation](https://html2rss.github.io/ruby-gem)
- [Installation, including GitHub Codespaces](https://html2rss.github.io/ruby-gem/installation)
- [CLI reference](https://html2rss.github.io/ruby-gem/reference/cli-reference)
- [MCP server](https://html2rss.github.io/ruby-gem/reference/mcp-server)
- [Request strategies](https://html2rss.github.io/ruby-gem/reference/strategy)
- [Selectors & pagination](https://html2rss.github.io/ruby-gem/reference/selectors#paginated-feeds)
- [Web application](https://html2rss.github.io/web-application)
- [Feed directory](https://html2rss.github.io/feed-directory)
- [GitHub Discussions](https://github.com/orgs/html2rss/discussions)

## Contributing

New here? Start at [Development setup](https://html2rss.github.io/get-involved/development-setup/): clone the workspace, run `make bootstrap` and `make doctor`.

Read the [contributing guide](https://html2rss.github.io/get-involved/contributing) and `AGENTS.md`. Run `make ready` before you open a pull request.

## License

MIT, see [LICENSE](LICENSE). [Sponsor on GitHub](https://github.com/sponsors/gildesmarais).
