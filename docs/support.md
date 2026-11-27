# Support

## Supported systems

- macOS 13.0 (Ventura) or later
- Apple Silicon and Intel — the download is a universal binary

## What each provider can and cannot tell you

| Provider | Accuracy | Source | If it stops working |
|---|---|---|---|
| Claude | Exact | Anthropic's usage endpoint | Open Claude Code and log in again |
| Codex | Exact, as of your last Codex session | The CLI's own session logs | Run Codex once |
| Grok | Exact, as of your last Grok session | The CLI's own billing log | Run Grok once |
| OpenDesign | **Live** | Coding Plan windows via Vela CLI | Install Vela and run `vela login` |
| Gemini | **Approximate** | Counted from local logs against a cap you set | Install or run Gemini CLI |

Codex and Grok publish no live endpoint, so their figures are as fresh as your
last session with them. A row saying "as of 2h ago" means exactly that.

**Gemini is an estimate.** Google publishes no quota, so the app counts today's
requests from local logs and divides by a daily cap that you enter in Settings.
Every Gemini number is marked with a `~`, and Gemini is never suggested as the
provider to switch to.

## Common questions

**`brew upgrade` says the latest version is already installed, but it isn't.**
Homebrew compares against its cached copy of the tap, and `brew upgrade` does
not refresh it. If that cached cask predates the release you are after, it
correctly concludes there is nothing to do — from a stale view. Run
`brew update` first:

```bash
brew update && brew upgrade --cask quotabar
```

`brew info --cask bbastia/tap/quotabar` prints the available version on its
first line and the installed one below. If those match but the app still looks
old, it was replaced on disk while the previous copy kept running: quit
QuotaBar from the popover and open it again. macOS keeps a running executable
in memory, so no upgrade changes what is already on screen.

**The menu bar shows an em dash.**
No provider could be read. Open the popover — each row states its own reason.

**A provider says "re-login".**
Its stored token expired. Open that CLI and log in; the app never logs in for
you and never refreshes anyone's token, because consuming a refresh token would
log you out of your own CLI.

**Everything says "gathering data".**
Rates need at least two readings over 15 minutes. Wait one or two refreshes.

**The advisor shows no recommendation.**
It needs 8 rising samples and 5 sessions of your own history before it will
guess at your pace. It stays quiet rather than guessing badly.

**I get no notifications.**
Check Settings → alerts are on, and macOS System Settings → Notifications →
QuotaBar. Alerts never fire for Gemini, because an estimate should not wake
anyone.

**Usage looks different from the CLI's own `/usage`.**
Compare timestamps first — Codex and Grok figures are from your last session.
If they still differ, export diagnostics and send them.

## Getting help

Export diagnostics from Settings, read the file (it is plain, readable JSON with
no credentials in it), then email it with a short description of what you
expected and what you saw.

Support: **biswajitbastia2@gmail.com**

## Cost

QuotaBar is free and open source under Apache-2.0. There is nothing to buy and
nothing to refund. If it has saved you a surprise rate limit, there is a support
link at [quotabar.app](https://quotabar.app) — entirely optional, and it changes
nothing about the app.

## Continuity Mode

If a handoff looks wrong, disable Continuity Mode, close the preview, and
re-enable only when you want another scan. Handoffs are deterministic local
summaries of selected evidence — not AI-generated rewrites. Pattern-based
secret warnings cannot prove content is safe; always review before copy.

## Activity Breakdown

Activity Breakdown sits below History on each provider page and estimates what
that provider's quota was used for: **Build & edit**, **Debug & test**,
**Plan & design**, **Review & explain**, **Research & explore**, and
**Unclassified**. The rows always add up to the provider's own reported total
for the selected quota window.

It is off until you turn it on in **Settings → Activity**. Once enabled,
QuotaBar reads recent user messages from local Claude Code and Codex session
logs and classifies them on this Mac. Conversation text is never stored or
sent; only aggregate category percentages are kept, for up to 14 days.

Common questions:

- **Why is so much Unclassified?** Usage from before you opted in, intervals
  with no matching message, ambiguous requests, and providers with no supported
  evidence all stay Unclassified. QuotaBar would rather show a gap than guess.
- **Why do Grok and Gemini show nothing but Unclassified?** Their local files
  expose billing or request counts, not trustworthy activity evidence. QuotaBar
  will not guess from billing data alone.
- **Why does the picker say "Current 5-hour window" and not "Today"?** A quota
  window need not line up with a calendar day.
- **How do I remove it?** Settings → Activity → **Delete activity history**
  deletes every stored aggregate. Turning the feature off does the same and
  stops scanning.
- **Does it judge my work?** No. It classifies what you asked for, never
  whether it succeeded, and never ranks providers or changes forecasts.

## Adaptive Spike Guard

Adaptive Spike Guard sits between the window gauges and History on the Claude and
Codex pages, and appears in the menu-bar popover only while a spike is live. It
tells you that the current burn is much faster than your own normal pace, how
much of the window has gone in how long, where there is room instead, and which
of your local projects might be behind it.

It is off until you turn it on in **Settings → Activity → Adaptive Spike Guard**.

Common questions:

- **Why does it say it is still learning?** A spike is measured against your own
  history. QuotaBar needs eight rate observations across two separate days for
  that provider, window and phase of the window before it will call anything
  abnormal.
- **Why did nothing fire when usage jumped?** A jump has to hold: at least 2.5×
  your median pace, at least 3% of the window consumed, sustained for five
  minutes across two evaluations. A brief burst is not a spike.
- **Why do Grok and Gemini never appear?** There is no session evidence for them
  and their totals are billing figures or approximations. They are out of scope,
  not quiet.
- **Why does a project say "possible contributor" instead of a percentage?**
  QuotaBar can see that a project has live sessions during the spike; it cannot
  see how much quota any one of them used. A number there would be invented.
- **Will it pause or stop my CLI?** No. QuotaBar never stops, pauses, kills, or
  launches a tool. Every action is yours: Expected, Remind me in 10 minutes,
  Silence until reset, view the provider, or copy one sentence of guidance.
- **Where do the project names live?** In memory, for as long as the spike is on
  screen. Nothing about a project or session is stored, exported, notified, or
  copied — the stored event is aggregate only, kept for up to 14 days.
- **How do I remove it?** Settings → Activity → **Clear Spike Guard history**
  deletes every stored spike event. Turning the feature off does the same and
  stops watching.
