# frozen_string_literal: true

module Html2rss
  module MCP
    class Outcome
      ##
      # Single source of truth for MCP agent instructions, next-step guidance,
      # and prompt bodies. {Server} delegates here — do not duplicate prose in
      # +server.rb+.
      class Playbook # rubocop:disable Metrics/ClassLength -- guidance copy table stays co-located
        # Closes every guidance that sends the agent to revise its input; advisory, the server keeps no count.
        REVISION_CAP = 'After two failed revisions, capture again or report the failure.'

        # Default guidance copy; {Outcome::NextStep::ALL} is built from these keys.
        GUIDANCE = {
          done: 'Done. Read payload for the result.',
          inspect: 'Call inspect next. Read payload for diagnostics (final_url, status, ' \
                   'scheme_downgrade, alternate_feeds, likely_js_shell, redirect_summary).',
          recon: 'Call recon next. Read payload for verdict and native_feed preference.',
          validate: "Call validate with yaml or a config hash (XOR, not both). #{REVISION_CAP}",
          apply: 'Call apply next. Confirm payload.item_count before shipping.',
          scrape: 'Call scrape for articles now. strategy auto already runs default (HTTPX) then Botasaurus ' \
                  'and promotes native RSS/Atom when present. Compare payload.scrape_url to the requested URL; ' \
                  'when payload.entry_resolution is present the items come from that page unless its reason is ' \
                  'no_in_scope_winner (every better page lay outside the requested section; retry with ' \
                  'resolution_scope site or use recon).',
          capture: 'Call capture for a reusable YAML draft, then follow next_step.',
          read_runtime: 'Read html2rss://runtime. Compare mcp_contract_version and catalog_fingerprint ' \
                        'to your cached tools/list before retrying unknown tools.',
          stop: 'Stop: no further tool call with the same input can change this result. ' \
                'Do not call inspect for this URL.',
          test: 'Call test next (schema + live extraction). Confirm payload.item_count, ' \
                'failure_kind, and payload.quality_report warnings before shipping.'
        }.freeze

        # Why a next step was chosen, appended to the step's guidance. Keyed by the decision, never by tool.
        REASONS = {
          not_html: 'The response is not an HTML page, so no strategy can extract articles from it.',
          unreadable_surface: 'No strategy can read this surface. Target a direct listing, changelog or ' \
                              'category URL instead.',
          js_shell: 'The page looks JS-rendered or blocked: retry scrape with strategy botasaurus once.',
          browser_missing: 'The page looks JS-rendered or blocked and Botasaurus is not configured: ' \
                           'set BOTASAURUS_SCRAPER_URL on the MCP process.',
          browser_exhausted: 'Default and Botasaurus already ran and found no articles; do not retry.',
          static_empty: 'Empty extract on a static page: capture may need selector hints.',
          capture_unusable: 'Capture found no articles to build selectors from; this page needs ' \
                            'hand-written selectors or a different URL.',
          capture_scrape_only: 'Capture drafted no selectors, but auto-source reads the page: scrape it.',
          transport_failed: 'The run failed outside extraction (payload.error_kind), so the config is not ' \
                            'necessarily wrong: inspect the URL, then test again.',
          test_failed: 'The config does not extract as written: revise it, then validate and test again.',
          mostly_dropped_without_url: 'The test passed, but more selector matches were dropped for having no URL ' \
                                      'than items were kept: narrow selectors.items or fix selectors.url, or ' \
                                      'capture again for a draft that reads the page, then validate and test.',
          apply_empty: 'The config renders zero items, so nothing can be shipped: revise the selectors ' \
                       '(title or description must match), validate, and test before applying again.'
        }.freeze

        # Guidance of a successful apply that saved the feed.
        SAVED_GUIDANCE = 'Done: the feed is stored in the local feeds directory at payload.saved.path; ' \
                         'an html2rss-web instance serves it when its local registry path is that directory.'

        # Error envelopes carry class, message, the input url and sparse error diagnostics only.
        ERROR_DIAGNOSTICS_HINT = 'Call inspect on payload.url (when present) for diagnostics; this error payload ' \
                                 'carries only class, message, url and sparse transport diagnostics.'
        # Guidance for an error whose next_step is inspect.
        ERROR_INSPECT_GUIDANCE = "The call failed and may succeed on retry. #{ERROR_DIAGNOSTICS_HINT}".freeze

        # Replaces {ERROR_INSPECT_GUIDANCE} when every attempted strategy timed out: the same request keeps failing.
        ERROR_TIMEOUT_GUIDANCE = 'Every attempted strategy timed out, so a retry is unlikely to help. ' \
                                 "#{ERROR_DIAGNOSTICS_HINT}".freeze

        # Appended to the validate guidance of a {ConfigError}: the message names the key path of the bad input.
        # Template rendered by {config_guidance}.
        CONFIG_GUIDANCE_TEMPLATE = 'The input is invalid: payload.%<message_key>s names the offending key or value. ' \
                                   'Fix it and call %<tool>s again.'
        private_constant :CONFIG_GUIDANCE_TEMPLATE

        # Appended when the request budget ran out: +max_requests+ is a published input of capture.
        ERROR_BUDGET_GUIDANCE = 'The request budget ran out: raise max_requests (capture) or lower max_pages, ' \
                                'then call the tool again.'

        # Guidance when the Botasaurus service could not be reached (kind +scraper_unavailable+), on an error envelope
        # or a failed test. Names the variable, never its value.
        SCRAPER_UNAVAILABLE_GUIDANCE = 'The Botasaurus service named by BOTASAURUS_SCRAPER_URL is unreachable, ' \
                                       'so the page was not fetched and this says nothing about the site. ' \
                                       'Start the service (or correct that variable in this process), ' \
                                       'then retry the same call.'

        # Appended to the validate guidance of a redirect downgraded from https to http.
        ERROR_RETRY_URL_GUIDANCE = 'Retry once with payload.retry_url, the https form of the redirect target.'

        # Appended to {GUIDANCE}+[:stop]+ on error envelopes, whose payload always has these fields.
        ERROR_STOP_GUIDANCE = 'Report payload.class and payload.message.'

        # The one statement of the selectorless capture draft, shared by the server instructions and the prompt.
        AUTO_SOURCE_DRAFT_CLAUSE = 'Capture may instead return an auto_source draft with no selectors: ' \
                                   'test and apply it as is.'

        # Appended to the guidance of a zero-item outcome whose payload carries +dom_outline+.
        OUTLINE_GUIDANCE = 'Zero items: payload.dom_outline lists the repeated containers on the page ' \
                           '(selector, count, sample, href); derive the items selector from it ' \
                           'instead of fetching the page.'

        class << self
          ##
          # Published MCP server instructions (decision tree for agents).
          #
          # @return [String]
          def instructions # rubocop:disable Metrics/MethodLength -- agent decision tree is the published contract
            <<~TEXT.strip
              html2rss MCP — decide which tool to call:

              1. Need articles now (no saved config)? → scrape (or batch_scrape for multiple)
                 - strategy "auto" runs default (HTTPX) → Botasaurus auto strategy. Do not retry with explicit default after auto.
                 - Empty scrape is still success (articles-now). Follow next_step / guidance.
                 - Compare payload.scrape_url to the requested URL; when payload.entry_resolution is present the items come from that page.
              2. Need a reusable feed YAML? → capture → test → apply
                 - capture returns YAML inside payload.yaml. Draft only: it carries registry.id (pass id to override; the default drops a URL query string, see payload.registry_id). If destination is html2rss-configs, capture with directory: true for directory.title, directory.topics and directory.summary, then set explicit channel title/url. Captured YAML has only an items selector, so keep enhance true; enhance false needs explicit title/url selectors.#{AUTO_SOURCE_DRAFT_CLAUSE}
                 - test runs schema + live extraction (min items). apply is the ship gate (isError on zero items). Confirm payload.item_count and payload.quality_report warnings (including enhance_gains when selectors.items.enhance is true). quality_report.suggestions maps a warning code to fixes ({ patch, summary }): deep-merge patch into the config and test again. Use compare_enhance on test for enhance on/off diagnostics.
                 - quality_report.rating (ok|poor, with rating_reasons) appears for automatic feeds only: poor means sparse (fewer than 5 items) or undated with short titles; it rates, it does not gate.
                 - validate alone is for schema-only checks; on success next_step is test.
              3. Weak scrape/capture or recon (final URL, status, https→http, rel=alternate feeds)? → inspect (or batch_inspect). Read likely_js_shell vs blocked_surface when articles_count is 0. When alternates warrant it, inspect next_step is recon.
              4. Have a config already? → validate (must succeed) → test → apply
              5. Schema / extractors / strategies / runtime → resources html2rss://schema|extractors|strategies|runtime
                 - runtime publishes version, mcp_contract_version, catalog_fingerprint, tools, botasaurus_configured, feeds_directory_configured, private_networks_allowed.
                 - Refresh tools/list when catalog_fingerprint differs from your cache.

              6. Keep track of shipped feeds? → apply with save true (needs HTML2RSS_FEEDS_DIR on this process; feeds_directory_configured in html2rss://runtime), then feeds to list and remove to delete by id. payload.saved names the saved feed and its local feeds directory (for your own instance, not for html2rss-configs contributions); an existing id needs force.

              Prefer capture for durable config; scrape / batch_scrape for one-shot extraction.
              Follow envelope next_step and guidance. Botasaurus needs BOTASAURUS_SCRAPER_URL in this process env (read html2rss://runtime; the URL is never returned).
            TEXT
          end

          ##
          # @param url [String]
          # @return [String]
          def scrape_webpage_prompt(url)
            <<~MSG.strip
              Scrape #{url} with scrape (strategy auto). One call is enough — auto already runs default then Botasaurus.
              Follow envelope next_step and guidance. Call inspect only if articles are empty/weak or you need diagnostics (final_url, status, scheme_downgrade, alternate_feeds). When inspect finds alternates, follow next_step to recon.
              Do not retry scrape with explicit default after auto. Read html2rss://runtime if next_step is read_runtime.
              Return payload.items (not a raw JSON array).
            MSG
          end

          ##
          # @param url [String]
          # @return [String]
          def capture_feed_config_prompt(url)
            <<~MSG.strip
              Build a reusable html2rss feed config for #{url}:
              1) capture — YAML is payload.yaml. Check payload.articles_count, payload.has_selectors, and payload.suggested_channel_url. enhance defaults to true: the YAML has only an items selector, and enhance fills title and url. #{AUTO_SOURCE_DRAFT_CLAUSE} When payload.native_feed is set, follow next_step (done — use the native feed).
              2) Follow next_step. If weak or you need recon, inspect then recon when alternates warrant it. Auto already hops to Botasaurus; do not retry capture with botasaurus unless default was blocked.
              3) test with yaml (or config hash) — schema + live extraction. On :schema, :min_items or :quality failure, revise the config, validate, then test again; after two failed revisions, capture again. On an :execution failure follow next_step (a failed fetch is not a config fault). Read payload.quality_report.enhance_gains when enhance is on, and apply a payload.quality_report.suggestions patch to clear its warning; optional compare_enhance compares enhance off vs on without changing shipped RSS.
              4) apply — isError if zero items. Confirm payload.item_count and payload.quality_report (including enhance_gains and suggestions) before shipping. quality_report.rating, when present, is poor for a sparse or undated automatic feed.
              If the destination is html2rss-configs, capture with directory: true for directory.topics and directory.summary, then set explicit channel title/url. Return YAML.
            MSG
          end

          ##
          # The one place guidance is composed: the chosen step's copy plus, optionally, why it was chosen.
          #
          # @param next_step [Outcome::NextStep]
          # @param reason [Symbol, nil] key of {REASONS}
          # @return [String]
          def guidance(next_step, reason = nil)
            [next_step.guidance, (REASONS.fetch(reason) if reason)].compact.join(' ')
          end

          ##
          # The one renderer of config-error guidance.
          #
          # @param message_key [String, Symbol] payload key holding the message (+message+ or +error_message+)
          # @param tool [String] tool to call again
          # @return [String]
          def config_guidance(message_key: 'message', tool: 'the tool')
            format(CONFIG_GUIDANCE_TEMPLATE, message_key:, tool:)
          end

          ##
          # Validate-step guidance of a failed tool that takes no config (scrape, inspect, recon, capture):
          # there is no config to validate, so it names the input and the tool to call again.
          #
          # @param tool [String]
          # @return [String]
          def input_error_guidance(tool)
            "#{config_guidance(tool:)} #{REVISION_CAP}"
          end

          ##
          # @param result [Html2rss::Curation::Recon::Result]
          # @param next_step [Outcome::NextStep]
          # @return [String]
          def recon_guidance(result, next_step)
            return guidance(next_step) unless result.scheme_downgrade

            "#{guidance(next_step)} HTTPS→HTTP downgrade detected: try one Botasaurus scrape before DROP."
          end
        end
      end
    end
  end
end
