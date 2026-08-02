# LLM Usage Menu Bar Widget — Design

**Date:** 2026-08-02
**Status:** Approved by user (brainstorming session)

## Purpose

A glanceable macOS menu bar display of usage-limit percentages for the LLM
subscriptions Biswajit uses (Claude Code, Codex, Grok, Gemini CLI; Cursor and
others later), so quota is never silently exhausted mid-work. Some limits
reset on 5-hour windows, some weekly; the widget shows both the percentage
used and time until reset.

## Decisions (from brainstorming)

- **Form factor:** menu bar app.
- **Data sources:** clean local sources only — reuse each CLI's existing
  credentials/logs. No browser-cookie scraping, no manual entry.
- **Menu bar text:** single worst-quota percentage (e.g. `⚡ 78%`),
  color-coded; details in the dropdown.
- **Implementation:** SwiftBar plugin — one Python script.

## Architecture

```
SwiftBar (brew install swiftbar)
  └─ ~/Library/.../SwiftBar plugins/llm_usage.5m.py   ← this repo, symlinked
       ├─ providers: claude, codex, grok, gemini      (one fetch function each)
       ├─ cache: ~/.cache/llm-usage/state.json        (last good reading per provider)
       └─ output: SwiftBar menu text (or --json for tooling/tests)
```

One executable Python script (stdlib only — `urllib`, `json`, `subprocess`,
`datetime`). SwiftBar re-runs it every 5 minutes (interval encoded in the
filename). Development target: the repo holds the script; installation is a
symlink into the SwiftBar plugins folder.

## Providers (v1)

Each provider is a function returning a common shape:

```python
{"name": "Claude", "windows": [
    {"label": "5h",   "used_pct": 62, "resets_at": "<iso8601>"},
    {"label": "week", "used_pct": 41, "resets_at": "<iso8601>"},
 ], "status": "ok" | "stale" | "not_connected" | "error", "detail": "..."}
```

- **Claude Code** — OAuth access token from macOS Keychain item
  `Claude Code-credentials` (fallback `~/.claude/.credentials.json`) →
  Anthropic OAuth usage endpoint (the numbers `/usage` shows): 5-hour and
  weekly utilization percentages + reset timestamps.
- **Codex** — primary source: most recent rate-limit snapshot from Codex
  CLI's own local session logs under `~/.codex/` (primary/secondary
  used-percent + reset windows, the numbers `/status` shows). Fallback: API
  call with the token in `~/.codex/auth.json`. Exact log path/field names
  verified against the installed CLI during implementation.
- **Grok** — installed Grok CLI (`~/.grok/bin/grok`): use its usage
  command/credentials. Exact invocation verified during implementation.
- **Gemini CLI** — best effort: daily request count derived from
  `~/.gemini` local logs vs. the known plan cap; displayed with a `~` to mark
  it approximate. If no reliable count exists, show "not supported" rather
  than a wrong number.
- **Cursor & others** — greyed "not connected" row. Adding a provider later
  means adding one fetch function returning the shape above.

## Display

- **Menu bar:** worst `used_pct` across all windows of all connected
  providers, e.g. `⚡ 78%`. Green < 60, yellow 60–85, red > 85. If every
  provider errors: `⚡ —`.
- **Dropdown, per provider:** name, one line per window with a text bar
  (`▓▓▓▓░░░░`), percentage, and `resets in 3h 12m` countdown.
- Stale cached readings are shown with `(stale Xm)` suffix.
- Error/not-connected rows are greyed with a one-line reason (e.g.
  `re-login: codex login`).
- Footer: `Refresh now` (SwiftBar refresh action) and `Open dashboards ▸`
  submenu linking each provider's usage page.

## Error handling

- Each provider fetch is independent, wrapped, and time-boxed (~5 s socket
  timeout). One failure never blanks the others.
- On fetch failure, fall back to the cached reading marked `stale`; only
  show an error row when there is no cache.
- Expired/invalid tokens map to a human "re-login via `<cli> login`"
  message, not a traceback.
- The script must always print valid SwiftBar output — a top-level
  try/except prints `⚡ err` with the exception in the dropdown.

## Testing

- Script runs standalone: `./llm_usage.5m.py` prints menu text;
  `--json` prints the raw provider structures.
- `test_llm_usage.py`: assert-based checks for the pure logic — threshold
  coloring, worst-pct selection, reset-countdown formatting, cache
  staleness — using canned provider dicts. No network in tests.
- Provider fetchers are verified manually against the live CLIs during
  implementation (their endpoints/log formats are the risky part and are
  confirmed empirically, not assumed).

## Out of scope (v1)

Threshold notifications, cookie-based scraping (Cursor/Grok web/Gemini app),
usage history/graphs, config file/UI, packaging beyond a symlink. All are
additive later.

## Risks

- **Undocumented endpoints/log formats** (Claude OAuth usage endpoint, Codex
  log schema, Grok CLI output) can change with CLI updates. Mitigation: the
  common provider shape isolates breakage to one function; stale-cache
  display keeps the widget useful while a fetcher is fixed.
- **Gemini approximation** may drift from Google's actual accounting; it is
  explicitly marked approximate.
