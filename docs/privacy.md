# Privacy

QuotaBar is a local-first app. It has no account, no server of its own, and no
analytics. This page describes exactly what it reads, what it stores, and what
leaves your Mac. The project website counts page views separately and is
described under [The website](#the-website); the app does not.

## What leaves your Mac

One thing, and only when a refresh runs:

| Request | Destination | Contains |
|---|---|---|
| Claude usage | `api.anthropic.com` | Your Claude Code access token, so Anthropic can tell us your usage |
| Update check | Your configured update host | The app version, when you have automatic updates on |

That is the complete list. Codex, Grok and Gemini figures are read from files
already on your disk — those three involve no network request at all.

There is **no** telemetry, no crash reporting service, no analytics SDK, and no
"anonymous usage statistics". With Continuity Mode **off** (the default), your
prompts, conversations, source code, file names and project names are never
read by QuotaBar, and there is nowhere for them to go. Continuity Mode is a
separate, explicit opt-in described below.

## What it reads

| Provider | Source | Notes |
|---|---|---|
| Claude | `~/.claude/.credentials.json` | Read-only. The token is sent to Anthropic and used nowhere else. |
| Codex | `~/.codex/sessions/**/rollout-*.jsonl` | For quota: only rate-limit records are parsed. Conversation content is skipped unless Continuity Mode is enabled (see below). |
| Grok | `~/.grok/logs/unified.jsonl` | Only the billing lines. The last 1 MB is read, not the whole file. |
| Gemini | `~/.gemini/tmp/*/logs.json` | Only entry types and timestamps are counted, never message text. |

Nothing in that list is ever modified, moved or deleted.

### About the Keychain

Claude Code keeps its current credentials in the macOS Keychain and leaves an
older copy in `~/.claude/.credentials.json`, so the file alone is routinely
weeks out of date. QuotaBar reads both and uses whichever is actually current.

The Keychain is read through `/usr/bin/security` with a five-second deadline,
not through `SecItemCopyMatching`. Reading another app's Keychain item makes
macOS raise an approval dialog, and the direct API call blocks uninterruptibly
until someone answers it — measured at ten minutes in testing. A subprocess can
be killed, so the worst case is bounded and a refresh can never hang.

macOS may ask you once to allow access to Claude Code's credentials. Choosing
"Always Allow" stops it asking again; declining simply falls back to the file,
and then to "please log in".

## Context Ledger

The Context page shows what loads into every request, by reading other
tools' configuration — never their conversations. Two things happen when the
Context page refreshes; a third, unrelated to the Context page, happens on
every usage refresh regardless of anything below.

### Configuration — always read, on every refresh, from four directories

| CLI | Path | What's extracted | What's kept |
|---|---|---|---|
| Claude | `~/.claude/CLAUDE.md` | Full text, for a token-size estimate | Estimated token count |
| Claude | `~/.claude/skills/**/SKILL.md` | Frontmatter `description` and body length | Name, description, estimated token count |
| Claude | `~/.claude/agents/*.md` | Frontmatter `description` and body length | Name, description, estimated token count |
| Claude | `~/.claude/plugins/cache/**/skills/**/SKILL.md` | Same as skills, plus whether the plugin is enabled per `~/.claude/settings.json` | Name, description, estimated token count, enabled state |
| Claude | `~/.claude.json` | MCP server *names* under `mcpServers` | Server name only |
| Codex | `~/.codex/AGENTS.md` | Full text, for a token-size estimate | Estimated token count |
| Codex | `~/.codex/config.toml` | MCP server names from `[mcp_servers.*]` tables | Server name only |
| Gemini | `~/.gemini/GEMINI.md` | Full text, for a token-size estimate | Estimated token count |
| Gemini | `~/.gemini/skills/**/SKILL.md` | Frontmatter `description` and body length | Name, description, estimated token count |
| Gemini | `~/.gemini/settings.json` | MCP server names under `mcpServers` | Server name only |
| Gemini | `~/.gemini/extensions/*/gemini-extension.json` | Extension `name` and `version` | Name and version |
| Grok | `~/.grok/config.toml` | MCP server names from `[mcp_servers.*]` tables | Server name only |
| Grok | `~/.grok/installed-plugins/*` | Directory names only — contents are never opened | Plugin name only |

An MCP server's tool schema is never read and never given a cost — only its
name. The schema exists only once the server is actually running, and
QuotaBar will not run other people's commands to find out what it is.

Every per-item token figure is a `~` estimate — four bytes per token, not a
real tokenizer — because no vendor ships one locally and asking an API to
count would spend the quota this app exists to protect. Only the one
headline total ever loses its `~`, and only once the opt-in transcript
scanner below has measured a real session's `usage` totals.

None of the above is ever written to. It is recomputed from disk on every
refresh and held in memory for the running app only — no context item, path
or token figure is written anywhere, and none appears in a diagnostics
export.

### Claude Code transcripts — opt-in, off by default

`~/.claude/projects/**/*.jsonl` is a different kind of file: those are
conversation transcripts, not configuration, and QuotaBar does not open a
single one of them unless you turn on "Detect unused MCP servers" in
Settings. With that setting off, `~/.claude/projects` is not enumerated at
all — no transcript is opened.

With it on, each transcript file is read and parsed in full, but only three
things are extracted: tool-use names, their timestamps, and the assistant's
`usage` totals (used to measure a session's real token cost instead of
estimating it). Message text never leaves the parse loop and is never
retained.

### The one carve-out: Codex's session logs, on unconditionally

Codex is the exception, and it predates this feature:
`~/.codex/sessions/**/rollout-*.jsonl` is read on every refresh whether or not
the transcript-scanner setting above is on. That is not part of the Context
Ledger and not new in this release — it is the same file QuotaBar has always
parsed to get Codex's own quota numbers (see the Codex row in **What it
reads** above), because Codex publishes no usage endpoint and writes its
rate-limit snapshots into that session log instead. Only the rate-limit
snapshot — percentages, window lengths, reset times — and a timestamp are
parsed out of each file; nothing else in the log is read.

## What it stores

| Path | Contents |
|---|---|
| `~/Library/Application Support/app.quotabar.QuotaBar/history.sqlite3` | Usage percentages over time, and completed billing-period peaks |
| macOS preferences for `app.quotabar.QuotaBar` | Your settings, plan prices you entered, and which alerts have already fired |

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

Quit QuotaBar, then:

```bash
rm -rf ~/Library/Application\ Support/app.quotabar.QuotaBar
defaults delete app.quotabar.QuotaBar
```

That removes everything the app has ever stored. Your Claude, Codex, Grok and
Gemini files are untouched by this, because they were never ours.

## Continuity Mode

Continuity Mode is **off by default** and uses a consent flag separate from
Context Ledger's "Detect unused MCP servers" evidence toggle. Turning one on
does not enable the other.

When Continuity Mode is **on**, QuotaBar may read recent Claude Code and Codex
conversation text so you can preview and copy a local handoff:

| Source | Path | What's extracted | Retention |
|---|---|---|---|
| Claude Code | `~/.claude/projects/**/*.jsonl` | Latest user and assistant **text** blocks only (at most 4,000 characters each), from at most the newest 20 candidate files, reading at most the last 524,288 bytes of each file | Held in memory only while Continuity is enabled; cleared when you dismiss the preview (draft + pack + Git evidence), disable Continuity (session cache too), or quit the app |
| Codex | `~/.codex/sessions/**/rollout-*.jsonl` | Same bounds for user `input_text` and assistant `output_text` message content | Same as Claude |

Tool inputs, tool outputs, command output, environment values, credentials,
source-file contents, and full diffs are never extracted. Git evidence uses
four bounded, read-only `/usr/bin/git` commands (no shell) for branch, short
status, diff --stat, and last commit subject only.

Nothing Continuity reads is stored in SQLite, UserDefaults, logs, analytics,
crash reports, or diagnostics. Diagnostics may export only:

- `continuityEnabled` (boolean)
- `continuityAlertsEnabled` (boolean)

The handoff Markdown is never written into your repository. V1 copies text to
the clipboard only after you review and click Copy. QuotaBar never sends a
prompt, never runs an AI CLI automatically, and never injects the launch
command into Terminal — "Open Terminal" only opens Terminal.app.

### Deleting Continuity state

1. Close the handoff preview — clears the built pack, draft, and workspace evidence.
2. Disable Continuity Mode in Settings — clears cached session excerpts.
3. Quit QuotaBar — releases all remaining in-memory Continuity state.
4. There is no handoff file to delete.

## The website

quotabar.app counts page views. This is separate from the app — the app itself
still has no analytics and still talks to nothing but the provider endpoints
listed above.

The counting happens on the server, not in your browser. There is no analytics
script, no cookie, no local storage, and no request to any third party. The only
JavaScript on the page is one first-party file that copies the install command to
your clipboard when you click the button. When you load the page, the Worker
serving it records:

- the path requested and the response status;
- the **hostname** of the referring site, if any — never the full referring URL;
- the country the request came from, as resolved at the edge;
- the user agent string;
- a per-day visitor token: your IP address and user agent hashed together with
  the current date, so one reader counts once a day.

Your IP address is never written down. The visitor token cannot be reversed to
recover it, and because the date is part of the hash, the same reader produces
an unrelated token tomorrow — there is no identifier that follows you between
days. Records are kept for three months, then expire automatically.

The source is `website-worker/index.js` in this repository.
