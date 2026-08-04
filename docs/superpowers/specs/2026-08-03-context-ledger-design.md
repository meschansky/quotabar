# Context Ledger — Design (Pillar 2)

**Date:** 2026-08-03
**Status:** Approved by user (brainstorming session)
**Builds on:** the shipped native app — providers, forecast, advisor, dashboard.

The capacity-advisor spec named three pillars and deferred two. This is the
second: the read-only environment audit. Work Analytics remains unspecified.

## Purpose

QuotaBar answers *"how much is left?"*. It does not answer the question its own
forecast provokes: **why is the window draining this fast?**

A large part of the answer is fixed overhead. Every skill, plugin, MCP server
and instruction file is billed on every request, before the user types
anything. Measured on the author's machine, one real Claude Code session opened
at **70,752 tokens** (`cache_creation_input_tokens` 41,715 +
`cache_read_input_tokens` 29,037, read from the transcript's own `usage`
record).

The Context Ledger makes that overhead visible, attributes it to the things
that cause it, and marks what is going unused. It is the same move the advisor
already made for providers: not a number, a decision.

## Decisions (from brainstorming)

- **Read-only.** Nothing under `~/.claude`, `~/.codex`, `~/.gemini` or
  `~/.grok` is ever written, renamed or deleted. The README's "opened
  read-only and never modified" promise stands unchanged.
- **Transcript evidence is opt-in**, off until enabled, with the reason stated
  at the toggle. It yields *which* servers and skills are actually used.
- **Global plus a per-project overlay.** The project list comes from the
  directory names under `~/.claude/projects` (28 on this machine). The disk is
  never crawled for projects.
- **A peer of the four providers**, in the existing dashboard rail — not a
  separate window. The point is to show setup cost next to the quota it eats.
- **No tokens-to-quota-hours claim.** See Honesty below.

## Architecture

Mirrors `Providers/`: one source per CLI behind a protocol, a pure engine, a
pure `Equatable` presentation. No new frameworks.

```
Context/
  ContextSource.swift          protocol — peer of UsageProvider
  ClaudeContextSource.swift
  CodexContextSource.swift
  GeminiContextSource.swift
  GrokContextSource.swift
  ContextEngine.swift          sources + evidence → ContextLedger
  TokenEstimator.swift         bytes → tokens, one disclosed heuristic
  SessionEvidence.swift        opt-in transcript scan (actor)
Features/Context/
  ContextPresentation.swift    pure, Equatable — same pattern as MenuBarPresentation
  ContextOverviewView.swift
  ContextListView.swift        skills · plugins · MCP servers
  InstructionsView.swift       the CLAUDE.md reader
```

`ContextEngine` is pure over injected inputs, like `ForecastEngine` and
`AdvisorEngine`, so the whole ledger is testable without a filesystem.

## What each source reads

Every path below was verified to exist on the development machine.

| CLI | Instructions | Skills | Plugins / extensions | MCP servers |
|---|---|---|---|---|
| Claude | `~/.claude/CLAUDE.md` | `~/.claude/skills/*/SKILL.md` | `plugins/installed_plugins.json`, `settings.json` → `enabledPlugins`, plugin skills under `plugins/cache/*/*/*/skills/*/SKILL.md` | `~/.claude.json` → `mcpServers`, plus per-project `projects.<path>.mcpServers` |
| Codex | `~/.codex/AGENTS.md` | — | `config.toml` → `[marketplaces.*]` | `config.toml` → `[mcp_servers.*]` |
| Gemini | `~/.gemini/GEMINI.md` | `~/.gemini/skills/*/SKILL.md` | `extensions/*/gemini-extension.json` + `extension-enablement.json` | `~/.gemini/settings.json` → `mcpServers` |
| Grok | — | — | `~/.grok/installed-plugins/`, `config.toml` → `[[marketplace.sources]]` | `config.toml` → `[mcp_servers.*]` |

Counts observed while designing: 23 Claude user skills, 184 plugin skills, 15
enabled plugins, 8 global Claude MCP servers (4 projects carry their own), 10
Codex, 2 Gemini, 2 Grok. Grok exposes no user instruction file, hence the gap
in the table. Skills also exist under `~/.qwen` and `~/.cursor`
in the identical `SKILL.md` format; those CLIs are **not** in scope for v1
because QuotaBar does not track their quota, but the parser is shared and
adding them later is a source file, not a redesign.

## Data model

```swift
enum ContextKind {
    case instructions, skill, pluginSkill, mcpServer, agent, command, hook
    /// A file that was found but could not be parsed. Present so an unreadable
    /// config shows as "could not read this" rather than shrinking the total.
    case unreadable
}

enum Scope: Equatable { case global, project(String) }

/// Where a cost lands. The distinction is the whole point of the feature.
enum LoadTiming {
    case always      // billed on every request
    case onInvoke    // billed only when the model reaches for it
}

struct ContextItem: Equatable, Identifiable {
    let cli: ProviderID
    let kind: ContextKind
    let name: String
    let detail: String          // the skill's own description, verbatim
    let path: URL
    let alwaysTokens: Int
    let onInvokeTokens: Int
    let enabled: Bool
    let scope: Scope            // .global or .project(name)
    let lastUsed: Date?         // nil unless evidence is enabled
}
```

## Token accounting

Two tiers, never conflated in the UI.

**Measured.** For Claude, the first assistant turn of a session records the
true startup cost in its `usage` block. `SessionEvidence` reads it. This is
vendor accounting, shown without a `~`.

**Estimated.** Attributing that total to individual items, and every figure for
Codex, Grok and Gemini, uses a byte heuristic. Shown with the `~` prefix the
app already uses for Gemini's approximate percentages — same convention, same
`approximate` flag, same meaning: *inferred, not reported*.

### Always-loaded versus on-invoke

Getting this wrong is the fastest way to lose the credibility the product runs
on, so it is a first-class field rather than a footnote.

| Thing | Always | On invoke |
|---|---|---|
| MCP server tool schemas | full schema | — |
| Skill / plugin-skill | frontmatter, ~30–50 tok | body |
| `CLAUDE.md` / `AGENTS.md` / `GEMINI.md` | whole file | — |
| Agent, slash command | name + description | body |

*"207 skills = 66k tokens"* is false and alarmist. *"207 skills ≈ 7k always
loaded, 66k only if invoked"* is true. The headline figure counts `always`
only; `onInvoke` is shown as a separate, quieter column.

## Pages

Added to the existing dashboard rail, below the providers and above
Subscriptions.

- **Context** — headline sentence (*"Your last Claude session opened at 70.7k
  tokens"* when measured, *"Your setup costs ~24k tokens before you type"* when
  estimated), per-CLI stacked bar, the five largest costs, the advisor verdict,
  and the project-overlay picker.
- **Skills** — every skill across the tracked CLIs, filter chips per CLI.
  Name, description, cost, last used, source (user / plugin / marketplace).
- **Plugins** — same layout, grouped by marketplace, showing enabled state.
- **MCP servers** — tool count and schema cost per server. Usually the largest
  line item, and the one with the clearest action.
- **Instructions** — list of instruction files on the left (global first, then
  the selected project's), rendered scrollable markdown on the right, with the
  file's size and token cost in the header. Read-only.

The project overlay is additive: selecting a project adds its `CLAUDE.md`,
`.claude/skills`, `.mcp.json` and `AGENTS.md` on top of the global baseline,
because that is how a real session stacks them.

## Session evidence

An actor, disabled by default.

- Scans `~/.claude/projects/<encoded-path>/<uuid>.jsonl` — 889 files, 828 MB
  on this machine. **Incremental**: the last byte offset per file is stored, so
  each pass reads only what is new.
- Extracts exactly three things: `tool_use` block names, their timestamps, and
  assistant `usage` totals. MCP tools are namespaced `mcp__<server>__<tool>`,
  so attribution per server is exact rather than inferred.
- Retains only aggregates — per-item call counts and a last-used date. Message
  text is never retained, and never leaves the parse loop.
- Stored in the existing SQLite history database, in its own table.

## Advisor integration

One line joins the existing advisor output:

```
Setup: 70.7k tokens last session · 35% of a 200k window
6 MCP servers unused in 30 days ≈ 61k
```

The two figures differ in kind and must stay visibly distinct: the first is
measured for one real session including whatever project overlay it loaded;
the second is an estimate, and wears its `≈`.

## Honesty

Two claims are deliberately not made:

1. **Tokens do not convert to quota hours.** The relationship between context
   tokens and Anthropic's 5-hour window is not public. *"Trimming this buys you
   two hours"* would be the most persuasive sentence in the product and there
   is no way to substantiate it. Percentage-of-window and absolute token counts
   are both defensible; that is what ships.
2. **Estimated attribution is estimated.** The measured total is real; the
   split across items is a heuristic, and carries the `~` everywhere.

## Error handling

Vendor formats will drift. Every parser degrades rather than fails:

- A missing directory or file yields no items, never an error state.
- An unparseable `config.toml`, `settings.json` or `SKILL.md` yields a single
  item of kind `.unreadable` naming the file, so the user sees *"could not read
  this"* instead of a silently short total.
- A ledger is rendered from whatever sources succeeded; one broken CLI never
  blanks the page.
- Evidence scanning failures are silent and non-blocking — the ledger still
  renders, without last-used dates.

## Testing

Same golden-fixture discipline used for the forecast and advisor ports.

- A checked-in synthetic home tree, `QuotaBarTests/Fixtures/context-home/`,
  containing a miniature `.claude`, `.codex`, `.gemini` and `.grok`, asserted
  against an expected `ContextLedger`. Real user directories are never read in
  tests.
- Per-parser tests for the degraded cases above: absent dir, malformed TOML,
  `SKILL.md` with no frontmatter, plugin installed but disabled.
- A test asserting `alwaysTokens` and `onInvokeTokens` are never summed into
  the headline figure.
- A test that every source opens files read-only and writes nothing, run
  against a fixture tree made immutable for the duration.
- A test that `DiagnosticsExporter` output contains no path, item name or
  token figure from the ledger. The exporter is already inclusion-based —
  *"nothing is included unless it is known to be safe"* — so this is a
  regression guard, not a new mechanism.
- Evidence tests run against a checked-in miniature `.jsonl` with two
  synthetic sessions, never the real 828 MB.

## Privacy and trust

This materially expands what the app reads, so the trust documents change with
the code, not after it:

- `docs/privacy.md` — the new paths, what is extracted, what is retained.
- `docs/trust.md` — a verification command for the read-only claim.
- `website/index.html` — the "exactly one outbound host" claim is unaffected;
  the ledger makes no network request of any kind. Say so explicitly.
- The onboarding flow gains the evidence opt-in, off, with its reason stated.

## Non-goals

- Editing, disabling or deleting anything. That is the management sub-project.
- Reconciling skills across CLIs. That is the sync sub-project.
- Qwen and Cursor. Parsed by the same code, but out of scope until their quota
  is tracked.
- Any network call.
