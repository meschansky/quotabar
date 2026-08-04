<img src="NativeApp/Artwork/quotabar-icon.png" alt="QuotaBar" width="112">

# QuotaBar

**See your AI quota before you hit it.**

A macOS menu-bar app for people who work across several AI CLIs. It shows how
much of each quota is left, forecasts whether you will run dry before it resets,
tells you which provider to use next, and reports whether each subscription is
actually earning its price.

Works with **Claude Code**, **Codex**, **Grok** and **Gemini CLI**. It reads the
credentials and logs those tools already keep — there is nothing to paste, and
nothing leaves your Mac except Claude's own usage endpoint.

[![CI](https://github.com/bbastia/quotabar/actions/workflows/ci.yml/badge.svg)](https://github.com/bbastia/quotabar/actions/workflows/ci.yml)
[![Licence](https://img.shields.io/badge/licence-Apache--2.0-blue.svg)](LICENSE)

<img src="docs/images/menu-bar.png" width="396"
     alt="The QuotaBar dropdown. Across the top: Use Codex now, with 9 hours left
          at your pace, fallback Grok, and chips reading quick fix and feature
          ready but long run not. Claude's 5-hour window is at 95% and forecast
          to empty 39 minutes before it resets; its weekly window is at 64% and
          on pace. Codex, Grok and Gemini are well under. Gemini's figure is
          marked as an estimate and carries no forecast.">


## Install

```bash
brew install --cask bbastia/tap/quotabar
```

Or download the notarised build from [quotabar.app](https://quotabar.app).
Requires macOS 13 or later. Universal — Apple Silicon and Intel.

QuotaBar is free and open source. If it saves you from one surprise rate limit,
[buy me a coffee](https://quotabar.app) — that is what keeps it maintained.

## What it does

**Tells you where you stand.** Every quota window as a capacity bar coloured by
zone, with a tick at your own alert threshold, a translucent forecast of where
you will be at reset, and a countdown to each one.

**Forecasts the wall.** From your own logged history it derives a burn rate and
answers the question a percentage cannot: *will this last?*

```
5h   ▓▓▓▓▓▓▓▓ 95%  resets in 45m
empty in ~40m — 39m before reset  ·  6.5%/h now · safe ≤4.1%/h
```

**Tells you where to go next.** `Use Codex now (≈9h) · fallback Grok (≈6h)`,
ranked by hours of *your* typical work each still has — and
`Ready for: quick fix ✓ · feature ✓ · long run ✗`, using your own p25/p50/p90
session lengths.

**Says whether the subscription is worth it.** Peak and average utilisation
across completed billing periods, and a verdict: cancel, downgrade, keep or
upgrade. Prices come only from what you enter — nothing is fetched or guessed.

**Warns you before it matters.** One notification per provider per reset period,
and never for an estimated number.

**Shows what's loading into every request.** A Context Ledger reads
`CLAUDE.md`, skills, agents, plugins and MCP server lists across all four
CLIs and estimates the token cost each one carries — read-only, recomputed
from disk each time, never written anywhere. An opt-in scan of Claude Code
transcripts adds measured (not estimated) figures and flags MCP servers
you have not touched in 30 days.


### Continuity Mode

Optional, off by default. When enabled, QuotaBar can prepare a **local** handoff from a recent Claude Code or Codex session to another provider with spare capacity. Message excerpts stay in memory, are never sent, and are never written into your repository. See [docs/privacy.md](docs/privacy.md#continuity-mode).

## Privacy

This app reads credentials that other tools own, so it should not get the
benefit of the doubt. Every claim below is one you can check yourself — see
**[docs/trust.md](docs/trust.md)** for the commands.

- It never asks you to paste a token.
- Exactly one outbound host: `api.anthropic.com`, for Claude only. The other
  three involve no network request at all.
- The token is read at request time and never stored, logged or exported.
- No telemetry, no analytics, no account.
- Other tools' files are opened read-only and never modified.

Full detail in [docs/privacy.md](docs/privacy.md). Security reports go to
[SECURITY.md](SECURITY.md), not a public issue.

## Documentation

| | |
|---|---|
| [Trust](docs/trust.md) | The claims above, and how to verify each one |
| [Privacy](docs/privacy.md) | What is read, stored and sent |
| [Support](docs/support.md) | Supported systems and troubleshooting |
| [Provider support](docs/provider-support.md) | Per-provider accuracy and limits |
| [Migration](docs/migration-from-swiftbar.md) | Moving from the SwiftBar widget |
| [Contributing](CONTRIBUTING.md) | Building, testing, and what gets rejected |

## Building from source

```bash
brew install xcodegen
cd NativeApp
bash scripts/generate_app_icons.sh && xcodegen generate
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' -only-testing:QuotaBarTests CODE_SIGNING_ALLOWED=NO
```

## Layout

    NativeApp/         the app
      QuotaBar/        source
      QuotaBarTests/   219 tests
      Artwork/         source artwork
      scripts/         release, signing, notarisation, appcast
    python-widget/     the superseded SwiftBar implementation — see below
    docs/              privacy, trust, support, provider accuracy, release gates

### About `python-widget/`

QuotaBar began as a SwiftBar plugin. That implementation is kept because the
Swift forecasting and advisor maths is tested against **golden fixtures
generated from it**, so the two cannot silently disagree. It is not shipped, and
it takes no new features.

## Licence and name

Code is [Apache-2.0](LICENSE). The name **QuotaBar** and the app icon are not —
fork freely, but ship under your own name.

Provider logos are the trademarks of their respective owners and are used only
to identify each product.
