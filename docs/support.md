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
| Gemini | **Approximate** | Counted from local logs against a cap you set | Install or run Gemini CLI |

Codex and Grok publish no live endpoint, so their figures are as fresh as your
last session with them. A row saying "as of 2h ago" means exactly that.

**Gemini is an estimate.** Google publishes no quota, so the app counts today's
requests from local logs and divides by a daily cap that you enter in Settings.
Every Gemini number is marked with a `~`, and Gemini is never suggested as the
provider to switch to.

## Common questions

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
LLM Usage. Alerts never fire for Gemini, because an estimate should not wake
anyone.

**Usage looks different from the CLI's own `/usage`.**
Compare timestamps first — Codex and Grok figures are from your last session.
If they still differ, export diagnostics and send them.

## Getting help

Export diagnostics from Settings, read the file (it is plain, readable JSON with
no credentials in it), then email it with a short description of what you
expected and what you saw.

Support and refunds: **biswajitbastia2@gmail.com**

## Refunds

If the app does not do what this page says it does, ask for a refund within 30
days of purchase and you will get one. Include your purchase email. No
diagnostics are required for a refund request.
