# Provider support

What each provider can actually tell you, and how we know. Nothing here is
claimed unless it has been verified against the running CLI on a real machine.

Last live verification: **2026-08-03**.

## Claude

| | |
|---|---|
| Data source | `https://api.anthropic.com/api/oauth/usage`, using the token Claude Code already stored |
| Credential source | macOS Keychain and `~/.claude/.credentials.json`, whichever is current (both read-only) |
| Accuracy | Live and exact |
| Windows | `5h`, `week`, and `opus` when the account has it |
| Login recovery | Open Claude Code and log in. The app never signs in for you. |
| Last live verification | 2026-08-03 — `5h=14.0000% resets_at=1785754800`, `week=65.0000% resets_at=1785801599`, identical to the Python reference |

Known limitations:

- **No token refresh, by design.** Anthropic rotates refresh tokens, so spending
  Claude Code's would log you out of your own CLI. An expired token becomes
  "re-login" and the last-known-good reading is shown as stale.
- **The Keychain is read through `/usr/bin/security`, with a deadline.**
  `SecItemCopyMatching` blocks uninterruptibly on the approval dialog macOS
  raises when one app reads another's item — measured at ten minutes. A
  subprocess can be killed, so the worst case is five seconds. The file alone is
  not enough: Claude Code leaves it weeks stale while the Keychain stays fresh.
- Only plans whose usage the endpoint reports are supported. No plan tier has
  been verified beyond the one on this machine.

## Codex

| | |
|---|---|
| Data source | `~/.codex/sessions/*/*/*/rollout-*.jsonl` |
| Accuracy | Exact, **as of your last Codex session** |
| Windows | `5h` (300 minutes) and `week` (10080 minutes) |
| Recovery | Run Codex once |
| Last live verification | 2026-08-03 — `week=4.0000% resets_at=1786165244`, identical to the Python reference |

Known limitations:

- There is no live endpoint. Figures are as fresh as your last session, and the
  row says "as of Nh ago" whenever that is over an hour.
- Only the newest five rollout logs are inspected.

## Grok

| | |
|---|---|
| Data source | `~/.grok/logs/unified.jsonl`, the `billing: fetched credits config` lines |
| Accuracy | Exact, **as of your last Grok session** |
| Windows | `week` for weekly periods, otherwise `quota` |
| Recovery | Run Grok once |
| Last live verification | 2026-08-03 — `week=35.0000% resets_at=1785769857`, matching the reference's `1785769856.996154` |

Known limitations:

- xAI exposes no usage API; this is entirely local-log derived.
- Only the last 1 MB of the log is read, so a very long-idle install may need one
  Grok session before a figure appears.
- Only weekly periods have been verified live. A monthly period would be labelled
  `quota` — that path is unit-tested but not live-verified.

## Gemini

| | |
|---|---|
| Data source | `~/.gemini/tmp/*/logs.json` |
| Accuracy | **Approximate** — an estimate, not a quota |
| Windows | `~day`, always marked approximate |
| Recovery | Install or run Gemini CLI |
| Last live verification | 2026-08-03 — `~day=0.0000% resets_at=1785781800`, matching the reference |

Known limitations:

- **Google publishes no quota.** The figure is today's request count divided by a
  daily cap that *you* enter in Settings. If your cap is wrong, the percentage is
  wrong.
- Because it is an estimate, Gemini is never suggested as the provider to switch
  to, and never raises an alert.
- Requests made outside the CLI are not counted.

## Cursor

Not supported. There is no local source we can read, and no endpoint we are
authorised to use. It is absent from the app rather than shown as broken.
