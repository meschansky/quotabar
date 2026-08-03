<img src="NativeApp/Artwork/llm-usage-icon.png" alt="LLM Usage icon" width="112">

# LLM Usage

Usage-limit percentages, burn-rate forecasts and subscription advice for
Claude Code, Codex, Grok and Gemini CLI. Reads each CLI's existing local
credentials and logs — no keys to paste, and nothing leaves your machine except
the providers' own usage endpoints.

## Layout

    NativeApp/       the macOS app — where the work happens now
      Artwork/       its source artwork
    python-widget/   the original SwiftBar implementation, kept as reference
      assets/        its own copy of the artwork
    docs/            privacy, support, provider accuracy, release gates

Nothing is shared between the two: `python-widget/` can be deleted outright
without touching the app.

## The macOS app

A native Swift/SwiftUI app in `NativeApp/`, on the `native-macos-app` branch. It
carries the same forecasting, advisor and subscription logic as the widget —
verified against it with golden fixtures generated *from* it — and adds a
dashboard, notifications and launch-at-login.

```bash
cd NativeApp && xcodegen generate
xcodebuild test -project LLMUsage.xcodeproj -scheme LLMUsage \
  -destination 'platform=macOS' -only-testing:LLMUsageTests CODE_SIGNING_ALLOWED=NO
```

- [Privacy](docs/privacy.md) — what is read, stored and sent
- [Support](docs/support.md) — supported systems and troubleshooting
- [Provider support](docs/provider-support.md) — per-provider accuracy and limits
- [Migration](docs/migration-from-swiftbar.md) — moving across, and back
- [Release checklist](docs/release-checklist.md) — the go/no-go gates

---

# The SwiftBar widget

The original implementation, in `python-widget/`. It stays until the app has had
a stable release: it is both the rollback path and the reference the app's
engines are tested against. Everything below describes it.

## Install
1. `brew install --cask swiftbar` and pick a plugin folder on first launch.
2. `ln -sf "$(pwd)/python-widget/llm_usage.5m.py" "<plugin folder>/llm_usage.5m.py"`

Refreshes every 5 min (rename `5m` in the filename to change).

The full-color mark is used by the native control-panel window. The menu-bar
title uses its matching monochrome version and shows the highest active quota
percentage beside it.

## Rows
- **Claude** — 5h / week windows from the account's usage endpoint.
- **Codex** — 5h / week from the CLI's local rate-limit snapshots
  ("as of X ago" = time of your last Codex session).
- **Grok** — weekly credit usage from the CLI's local billing log
  ("as of X ago" = time of your last Grok session).
- **Gemini** — approximate: today's request count from local logs vs
  `GEMINI_DAILY_CAP` in the script.
- **Cursor** — not connected (no supported local source yet).

"re-login: …" rows mean that CLI's token expired — open/log into that CLI.

## Control panel

Click **Open panel** in the dropdown for a native window showing, per CLI:
usage as segmented gauges (with the 85% danger line marked), the system
instructions file (`CLAUDE.md`, `AGENTS.md`, `GEMINI.md`, Grok's
`config.toml`), installed plugins, and skills with descriptions — each with
an Open button that jumps to the real file. Read-only apart from **Refresh**,
which re-runs the widget. The icon rail switches CLI; the strip along the
bottom keeps the other CLIs' worst window in view.

The panel needs a Python with tkinter; the widget picks python.org
3.14/3.13 if installed, else Apple's `/usr/bin/python3`.

Provider tiles and dropdown rows use each vendor's own brand mark
(`python-widget/assets/logos/`, rendered from the SVGs bundled with
CodexBar.app). The logos are trademarks of their respective owners and are used
here only to identify each product in a personal dashboard.

## Usage coach

Every tick appends each window's reading to `~/.cache/llm-usage/history.jsonl`
(14-day retention). From that history the widget derives a burn rate and
answers the question a raw percentage can't:

```
5h   ▓▓▓▓▓▓▓▓ 95%  resets in 45m
lasts to reset with 0% spare  ·  6.5%/h now · safe ≤6.5%/h
```

- **SAFE** — pace holds to reset; shows the percentage you'd have spare.
- **TIGHT** — marginal either way.
- **UNSAFE** — forecast to run dry before reset; shows how long before
  (`empty in ~40m — 39m before reset`). The menu bar title turns red with `!`.

A macOS notification fires when a window turns UNSAFE or crosses 90%, at most
once per reset period — it re-arms automatically after each reset, or after
usage recovers below 85%. Notifications are best-effort: if SwiftBar lacks
Notification permission, or Focus is on, only the menu bar shows the warning.

When one provider is nearly out and another has real headroom, both the
dropdown and the notification carry a switch hint —
`Claude 5h nearly out — Codex week at 3%`. Gemini is never suggested as the
alternative, since its numbers are approximations rather than a real quota.

Rates need two readings, so everything reads "gathering data…" for the first
~10 minutes after install.

## Capacity advisor

The advisor learns, from your own logged history, how fast you burn quota
while actually working and how long your sessions usually run. From that it
answers two questions the raw percentages can't:

- **Which provider now** — `Use Codex now (≈9h) · fallback Grok (≈6h)`,
  ranked by hours of *your* typical work each still has.
- **Can I finish this** — `Ready for: quick fix ✓ · feature ✓ · long run ✗`.
  A task fits if the quota covers it, or if the window refills before you'd
  run out. Task sizes are your own p25/p50/p90 session lengths.

Both appear in the dropdown and on each provider in the panel. Until there is
enough history (8 rising samples, 5 sessions) they are simply omitted.

### Subscription report

The `$` tile in the panel rail shows one row per provider: peak and average
utilization across completed billing periods, and a verdict — **cancel**
(peak under 10%), **downgrade** (under 40%), **upgrade** (hit 95%+), or
**keep**. Period peaks are kept indefinitely, so the verdict sharpens over
months even though raw samples expire after 14 days.

To see money instead of just percentages, copy `python-widget/plans.example.json` to
`~/.config/llm-usage/plans.json` and put in what you actually pay. Nothing is
guessed and no prices are fetched; without the file you get utilization only.

## Dev
- `./python-widget/llm_usage.5m.py` — prints menu text; `--json` for raw data.
- `cd python-widget && python3 test_llm_usage.py` — offline unit tests (widget + coach).
- `cd python-widget && python3 test_llm_panel.py` — offline unit tests (panel).
- `cd python-widget && python3 test_llm_advisor.py` — offline unit tests (advisor).
- `python3 NativeApp/LLMUsageTests/Fixtures/generate_fixtures.py` — regenerates
  the golden fixtures the Swift tests compare against.
