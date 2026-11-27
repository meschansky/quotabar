# Privacy

QuotaBar is a local-first app. It has no account, no server of its own, and no
analytics. This page describes exactly what it reads, what it stores, and what
leaves your Mac. The project website counts page views separately and is
described under [The website](#the-website); the app does not.

## What leaves your Mac

Usage requests run during refresh.

| Request | Destination | Contains |
|---|---|---|
| Claude usage | `api.anthropic.com` | Your Claude Code access token, so Anthropic can tell us your usage |
| OpenDesign usage | OpenDesign Cloud, via Vela CLI | The Vela session and current workspace ID |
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
| OpenDesign | Signed-in Vela CLI | QuotaBar checks for the local config file and lets Vela handle credentials. It reads the workspace ID and quota windows from command output. Project records returned by workspace discovery are discarded. |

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
five bounded, read-only `/usr/bin/git` commands (no shell) for branch, short
status, diff --stat, last commit subject, and the current commit SHA only. A
return handoff may run one more: `diff --stat <sha>..HEAD`, and only when the
stored baseline is a full 40-character object name.

Nothing Continuity **reads** is stored in SQLite, UserDefaults, logs,
analytics, crash reports, or diagnostics. Diagnostics may export only:

- `continuityEnabled` (boolean)
- `continuityAlertsEnabled` (boolean)

The handoff Markdown is never written into your repository. Text reaches the
clipboard only after you review and click Copy. QuotaBar never sends a
prompt, never runs an AI CLI automatically, and never injects the launch
command into Terminal — "Open Terminal" only opens Terminal.app.

### Tracked handoffs

Copying a handoff starts tracking it, so QuotaBar can tell you when a matching
session appears in the same project and offer a return handoff later. Nothing
is added to the copied prompt — no relay token, no identifier — so detection is
inference from local session files, never a report from the other provider.

This is the one piece of Continuity state that survives a relaunch. Each
tracked handoff stores, in UserDefaults:

| Stored | Never stored |
|---|---|
| The two provider IDs | The repository path or name |
| Opaque session fingerprints | Prompts or assistant responses |
| A SHA-256 fingerprint of the project path | The handoff Markdown |
| Timestamps (copied, picked up, last activity) | File names or diff contents |
| Git branch, commit SHA, changed-file count, and a hashed digest of the short status | The status lines themselves |
| The tracking status | Anything from your environment or credentials |

At most 10 are kept, and unfinished ones are deleted after seven days. Turning
Continuity Mode off deletes every one of them immediately, and none of them can
be written while it is off. Diagnostics exports exclude them entirely.

QuotaBar reports only what it can observe locally. "Picked up" means a matching
session file appeared and changed — never that the other assistant is working,
succeeding, or finished, and never a completion percentage.

### Deleting Continuity state

1. Close the handoff preview — clears the built pack, draft, and workspace evidence.
2. Disable Continuity Mode in Settings — clears cached session excerpts and
   deletes every tracked handoff.
3. Quit QuotaBar — releases all remaining in-memory Continuity state.
4. There is no handoff file to delete.

## Activity Breakdown

Activity Breakdown estimates what a provider's quota was used *for*. It is
**off by default** and has a **separate opt-in** from both Context Ledger
evidence and Continuity Mode: enabling any one of the three never enables
another.

### What it reads, once you turn it on

| Path | Read |
|---|---|
| `~/.claude/projects/**/*.jsonl` | Your own message text, message timestamps, tool **names**, and assistant token totals |
| `~/.codex/sessions/**/rollout-*.jsonl` | Your own `input_text` message text, message timestamps, tool-call **names**, and per-turn token totals |

It does not extract assistant replies, reasoning, tool inputs or outputs, shell
commands, command output, file contents, file names, repository paths, project
names, Git diffs, environment values, or vendor session IDs. Injected system
reminders, hook payloads, and system/developer instructions are skipped rather
than classified.

Each refresh reads at most 2 MB per file, from at most 40 files modified in the
last 14 days, and never re-reads what it has already seen. A file seen for the
first time is picked up from the last 2 MB of complete records, so an existing
transcript's backlog is skipped rather than trawled — usage from before you
opted in is not attributable anyway, and stays Unclassified.

Your message text exists only inside the classification call, which runs on
this Mac and is plain deterministic code — no AI API, no remote model, no
downloaded classifier, and no new outbound host. The text is released before
the scanner returns. What comes back is a category, a confidence, two
timestamps, and an optional token count.

### What it stores

Only aggregate rows in the same SQLite file as your usage history: provider,
quota-window label, reset time, an interval, a category, a quota percentage,
and a confidence. Conversation text is **never stored or sent**. Those rows
follow the same **14 days** retention as raw usage samples.

Categories are QuotaBar's local estimate, never a vendor-reported fact. The
provider's own total stays authoritative, and the rows always add up to it —
anything QuotaBar cannot attribute stays visibly **Unclassified**, including
usage that happened before you turned the feature on. Grok and Gemini have no
local evidence QuotaBar trusts, so their breakdown is entirely Unclassified;
QuotaBar will not guess from billing data alone.

### Deleting your activity data

1. **Settings → Activity → Delete activity history** — deletes every stored
   aggregate row and clears the scanner's in-memory position.
2. Turning Activity Breakdown **off** does both of those *and* stops all
   transcript scanning.
3. Your usage history, forecasts, Context Ledger and Continuity data are
   untouched by either action.

Diagnostics exports say only whether the feature is enabled and whether its
last scan succeeded — never a category, percentage, coverage figure, segment
count, or file path.

## Adaptive Spike Guard

Adaptive Spike Guard warns you when Claude or Codex is burning quota much faster
than *your* normal pace. It is **off by default** and has **its own opt-in**,
separate from Context Ledger evidence, Continuity Mode, and Activity Breakdown:
enabling any one of the four never enables another.

### What "abnormal" means

The comparison is against your own recorded usage history — never a fixed
threshold and never anyone else's data. QuotaBar needs at least eight rate
observations across at least two different local days for the same provider,
quota window and phase of that window before it will claim a baseline at all;
until then the card says it is still learning and nothing can fire.

A window is only called a spike when the current burn is at least 2.5× your
median pace (or 1.25× your 90th-percentile pace), has consumed at least 3% of
the window, and has *stayed* that way for five minutes across two separate
evaluations. It closes again only after two consecutive readings back near
normal. Claude and Codex are the only providers watched — Grok, Gemini, and any
window whose numbers are approximate are never alerted on.

### What it reads, once you turn it on

The same one scan Activity Breakdown uses, plus your own recorded usage samples.
The only field added to that scan for this feature is the working-directory name
of each live session — Claude's top-level `cwd` and Codex's
`session_meta.payload.cwd` — converted to a display name **inside the decoder**,
so only the last path component ever exists in memory and the full path never
does.

**Project names and session identifiers are held in memory only.** They exist to
answer "which of my projects is doing this?" while the spike is happening, are
rebuilt from each fresh scan, and die with the process. They are never written to
SQLite or preferences, never logged, never exported in diagnostics, never put in
a notification, and never copied to the clipboard.

A project row is a correlation, not a measurement. QuotaBar can see that a
project has live sessions; it cannot see how much quota any one of them used. So
a row says a project is a `likely` or `possible` contributor and never assigns it
a percentage.

### What it stores

One aggregate row per spike event, in the same SQLite file as your usage history:
the provider, the window label, the reset time, when the event started and was
last seen, the observed rate, your baseline median and 90th-percentile rates, the
multiple, the percentage consumed, the phase, your answer (Expected, Remind me,
Silence until reset), and a reminder time. There is no column for a project,
path, session, prompt, tool payload, or category — and no way to write one.
Those rows follow the same **14 days** retention as raw usage samples.

Notifications say the percentage, the span, the multiple of your normal pace, and
a count of live local sessions. They never name a project, a path, or a category,
because macOS shows a notification on the lock screen.

### What it will never do

QuotaBar **never stops**, pauses, kills, launches, resumes, or sends work to a
CLI. Every action on the card is yours: mark the spike Expected, ask to be
reminded in ten minutes, silence it until the window resets, open the provider
page, or copy one sentence of guidance ("Pause new Claude work and continue in
Codex; QuotaBar shows safer capacity there."). Nothing is done to a running tool
on your behalf.

If the evidence scan fails, or a window has no reset time, or your history cannot
be read, that one window reports itself unavailable and nothing else changes: no
alert, no stored event, and no effect on usage refresh, forecasts, Activity
Breakdown, Continuity, or ordinary notifications.

### Deleting your spike data

1. **Settings → Activity → Clear Spike Guard history** — deletes every stored
   spike event and clears the guard's in-memory state.
2. Turning Adaptive Spike Guard **off** does both of those *and* stops watching.
3. Your usage history, forecasts, activity aggregates, Context Ledger and
   Continuity data are untouched by either action.

Diagnostics exports say only whether the feature is enabled, whether its last
refresh succeeded, and how many windows are in each state — never a provider,
window, rate, multiple, event ID, category, or project.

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
