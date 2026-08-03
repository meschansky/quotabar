# Privacy

LLM Usage is a local-first app. It has no account, no server of its own, and no
analytics. This page describes exactly what it reads, what it stores, and what
leaves your Mac.

## What leaves your Mac

One thing, and only when a refresh runs:

| Request | Destination | Contains |
|---|---|---|
| Claude usage | `api.anthropic.com` | Your Claude Code access token, so Anthropic can tell us your usage |
| Update check | Your configured update host | The app version, when you have automatic updates on |

That is the complete list. Codex, Grok and Gemini figures are read from files
already on your disk — those three involve no network request at all.

There is **no** telemetry, no crash reporting service, no analytics SDK, and no
"anonymous usage statistics". Your prompts, conversations, source code, file
names and project names are never read, and there is nowhere for them to go.

## What it reads

| Provider | Source | Notes |
|---|---|---|
| Claude | `~/.claude/.credentials.json` | Read-only. The token is sent to Anthropic and used nowhere else. |
| Codex | `~/.codex/sessions/**/rollout-*.jsonl` | Only rate-limit records are parsed. Conversation content is skipped. |
| Grok | `~/.grok/logs/unified.jsonl` | Only the billing lines. The last 1 MB is read, not the whole file. |
| Gemini | `~/.gemini/tmp/*/logs.json` | Only entry types and timestamps are counted, never message text. |

Nothing in that list is ever modified, moved or deleted.

### About the Keychain

Claude Code keeps its current credentials in the macOS Keychain and leaves an
older copy in `~/.claude/.credentials.json`, so the file alone is routinely
weeks out of date. LLM Usage reads both and uses whichever is actually current.

The Keychain is read through `/usr/bin/security` with a five-second deadline,
not through `SecItemCopyMatching`. Reading another app's Keychain item makes
macOS raise an approval dialog, and the direct API call blocks uninterruptibly
until someone answers it — measured at ten minutes in testing. A subprocess can
be killed, so the worst case is bounded and a refresh can never hang.

macOS may ask you once to allow access to Claude Code's credentials. Choosing
"Always Allow" stops it asking again; declining simply falls back to the file,
and then to "please log in".

## What it stores

| Path | Contents |
|---|---|
| `~/Library/Application Support/com.biswajitbastia.LLMUsage/history.sqlite3` | Usage percentages over time, and completed billing-period peaks |
| macOS preferences for `com.biswajitbastia.LLMUsage` | Your settings, plan prices you entered, and which alerts have already fired |

Your access tokens are **never** stored by this app. It reads them at the moment
of a request and keeps nothing.

## Retention

- Raw usage samples are kept for **14 days**, then deleted automatically.
- Completed billing-period peaks — a date and a percentage — are kept
  indefinitely, capped at 60 per provider and window. This is what lets the
  subscription verdict sharpen over months without keeping months of raw data.

## Diagnostics

If you export diagnostics for support, the file contains only:

- the app version, macOS version and processor architecture;
- each provider's status, window labels, and how long ago it last succeeded;
- your settings, with plan prices reduced to a count.

It is deliberately built by inclusion rather than by filtering: tokens,
`Authorization` headers, email addresses, home-directory paths and your usage
percentages are all removed, and the file is pretty-printed so you can read the
whole thing before deciding to send it.

## Deleting your data

Quit LLM Usage, then:

```bash
rm -rf ~/Library/Application\ Support/com.biswajitbastia.LLMUsage
defaults delete com.biswajitbastia.LLMUsage
```

That removes everything the app has ever stored. Your Claude, Codex, Grok and
Gemini files are untouched by this, because they were never ours.
