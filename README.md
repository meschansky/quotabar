<img src="NativeApp/Artwork/quotabar-icon.png" alt="QuotaBar" width="112">

# QuotaBar

**See your AI quota before you hit it.**

A macOS menu-bar app for people who work across several AI CLIs. It shows how
much of each quota is left, forecasts whether you will run dry before it resets,
tells you which provider to use next, and reports whether each subscription is
actually earning its price.

Works with **Claude Code**, **Codex**, **Grok**, **Gemini CLI**, and
**OpenDesign Coding Plan**. Claude fetches usage from Anthropic. OpenDesign
uses the signed-in Vela CLI. The other providers read local logs.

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

Upgrading with `brew upgrade --cask quotabar` alone can report that you are
already current when you are not — Homebrew checks its cached copy of the tap.
Run `brew update` first, then quit and reopen QuotaBar so the new build is the
one actually running. See [docs/support.md](docs/support.md#common-questions).


## What it does

**Tells you where you stand.** Every quota window as a capacity bar coloured by
zone, with a tick at your own alert threshold, a translucent forecast of where
you will be at reset, and a countdown to each one.

<img src="docs/images/overview.png" width="880"
     alt="The Overview page. Four figures across the top: about 15 hours of
          capacity at your pace with Codex holding the most headroom, 1 of 6
          windows at risk, the next reset in 45 minutes, and $150 a month of
          spend with about $30 recoverable. Below, a recommendation to use
          Codex now for about 9 hours of typical work, with chips marking quick
          fix and feature as ready and long run as not, beside today's work
          plan covering 6 of 8 hours. A provider table lists Claude, Codex,
          Grok and Gemini with their quota windows, burn rate, trend and next
          reset; Claude is flagged as running dry 35 minutes early and Gemini
          is marked estimated.">

The dashboard is the same numbers with room to explain themselves — every
figure traces back to a window, a burn rate, or something you entered.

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

<img src="docs/images/subscriptions.png" width="880"
     alt="The Subscriptions page. Total spend $150 a month across three plans,
          39% average utilisation, $3.85 per utilised point, and about $30 a
          month recoverable. A plans table gives each provider its price,
          average and peak utilisation, per-period history and a verdict:
          keep for Claude at 73/80%, keep for Codex at 41/61%, cancel for Grok
          at 3/5% saving $30 a month, and needs data for Gemini. Each verdict
          below carries its confidence, the number of completed periods it is
          based on, and a Why link. A footer notes that prices come only from
          what you enter and that QuotaBar never cancels anything for you.">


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

Once you copy a handoff, QuotaBar keeps watching: when a session for the target provider appears in the same project it says the handoff was picked up, and when the original provider has capacity again it offers a return handoff carrying what changed in the repository since. Detection reads local session files only — nothing is added to the copied prompt, and QuotaBar never claims the work is going well or is finished. What it stores to do this is metadata only: [docs/privacy.md](docs/privacy.md#tracked-handoffs).

<img src="docs/images/handoff.png" width="396"
     alt="The dropdown with a Continuity suggestion. Above the provider list,
          a card reads: Claude may run out in about 41 hours. Grok has about
          7.2 hours available. Prepare a handoff without re-explaining the
          project — with a note that the target capacity uses an estimated
          pace, and a Prepare handoff button. Below it Claude, Codex, Grok and
          Gemini each show their windows and when they are forecast to empty.">


### Activity Breakdown

Optional, off by default, with its own opt-in. See an estimated breakdown of
what consumed your quota — **Build & edit**, **Debug & test**, **Plan &
design**, **Review & explain**, **Research & explore**, and **Unclassified** —
below History on each provider page. The rows add up exactly to the provider's
own reported total for the selected quota window.

Claude and Codex activity classification runs locally after you opt in.
Conversation text is never stored or sent; only aggregate category percentages
are retained, for up to 14 days. Usage QuotaBar cannot attribute — including
everything before you enabled it — stays visibly Unclassified, and Grok and
Gemini and OpenDesign stay entirely Unclassified because QuotaBar will not guess from billing
data alone. See [docs/privacy.md](docs/privacy.md#activity-breakdown).

### Adaptive Spike Guard

Optional, off by default, with its own opt-in. Warns when Claude or Codex is
burning quota much faster than **your** normal pace — measured against your own
history, never a fixed threshold. A jump has to hold to count: at least 2.5× your
median pace, at least 3% of the window, sustained for five minutes across two
evaluations. Spike Guard watches only Claude and Codex.

While a spike is live the card says how much went in how long, the multiple of
your usual pace, where there is room instead, and — if you ask — which of your
local projects have sessions running. Those project names live in memory only:
the stored event is aggregate numbers and your own answer, notifications never
name a project, and a project row says `likely` or `possible` rather than
inventing a percentage QuotaBar cannot measure. QuotaBar never starts, stops, or pauses coding sessions.
See [docs/privacy.md](docs/privacy.md#adaptive-spike-guard).

## Privacy

This app reads credentials that other tools own, so it should not get the
benefit of the doubt. Every claim below is one you can check yourself — see
**[docs/trust.md](docs/trust.md)** for the commands.

- It never asks you to paste a token.
- Claude uses `api.anthropic.com` for usage. OpenDesign uses the Vela CLI to
  contact OpenDesign Cloud. Codex, Grok, and Gemini usage is read locally.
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
