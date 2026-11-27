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

## OpenDesign

Install the [official Vela CLI](https://github.com/nexu-io/open-design/blob/main/deploy/README.md)
and run `vela login` in Terminal. Enable OpenDesign in QuotaBar's Providers
settings. The workspace needs an active Coding Plan.

QuotaBar gets the workspace ID from `vela team-projects list`, then reads
`codingPlan.windows` from `vela billing preflight --workspace-id <id> --format json`.
The five-hour and seven-day percentages come from used credits divided by the
limit, capped at 100% for display. Reset times come from the corresponding
windows. Vela handles credentials using its existing local session.

## Cursor

Not supported. There is no local source we can read, and no endpoint we are
authorised to use. It is absent from the app rather than shown as broken.

## Activity Breakdown support

Which providers can have their quota attributed to an activity category, once
the separate Activity Breakdown consent is on. Support is never inferred from a
provider merely having a usage adapter.

| Provider | Activity classification | Why |
|---|---|---|
| Claude | Supported | `~/.claude/projects/**/*.jsonl` contains real user turns, tool names, timestamps, and assistant token totals |
| Codex | Supported | `~/.codex/sessions/**/rollout-*.jsonl` contains `input_text` user turns, tool-call names, and per-turn `token_count` totals |
| Grok | Not classifiable | The verified local source is a billing percentage, not activity evidence |
| Gemini | Not classifiable | The parser sees request types and timestamps only, and its quota total is already approximate |

Grok and Gemini still render the card, with their entire total shown as
**Unclassified** — QuotaBar will not guess from billing data alone. A future
provider gains support only with its own adapter, sanitized fixtures, privacy
documentation, and live-format verification.

## Adaptive Spike Guard support

Which providers can be watched for an abnormal burn rate, once the separate
Adaptive Spike Guard consent is on.

| Provider | Spike watching | Why |
|---|---|---|
| Claude | Supported | Measured windows with reset times, plus `~/.claude/projects/**/*.jsonl` sessions whose `cwd` names a live project |
| Codex | Supported | Measured windows with reset times, plus `~/.codex/sessions/**/rollout-*.jsonl` sessions whose `session_meta.payload.cwd` names a live project |
| Grok | Never watched | The verified local source is a billing percentage; there is no session evidence and no reliable window pace |
| Gemini | Never watched | The quota total is already approximate, so a "rate" would be an inference on top of an inference |

Grok and Gemini are out of scope rather than quiet: no card, no event, no alert.
Any window a provider reports as approximate is excluded for the same reason,
even on a supported provider. A spike is measured against your own history, so a
supported provider still says nothing until it has eight rate observations across
two separate days for that window and phase.

The project names in a spike card come from the working-directory name of a live
session and exist in memory only. They are a correlation — `likely` or `possible`
— never a measured share of the quota, because local session evidence cannot
support one.

Codex format note (verified 2026-08-05 against sanitized fixtures): only
`response_item` user `message` records with `input_text`, `response_item`
function/tool-call `name` values, and `event_msg` `token_count`
`info.last_token_usage` totals are read. `total_token_usage` is deliberately
ignored because it is cumulative per rollout and would make later segments look
heavier than earlier ones.
