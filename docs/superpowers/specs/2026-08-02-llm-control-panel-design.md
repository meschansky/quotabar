# LLM Control Panel — Design

**Date:** 2026-08-02
**Status:** Approved by user (brainstorming session)
**Builds on:** 2026-08-02-llm-usage-widget-design.md (shipped)

## Purpose

A native macOS window, launched from the existing SwiftBar usage widget, that
shows everything installed for each LLM CLI in one place: usage, the
system-level instructions file, plugins, and skills — for Claude, Codex,
Grok, Gemini, and future CLIs.

## Decisions (from brainstorming)

- **Form factor:** native window via Python + tkinter (stdlib only, one new
  file). Not HTML, not Swift, not SwiftBar submenus.
- **Interactivity:** view + open-in-editor. Every listed file/folder has an
  Open action (`open -t` for files, `open` for folders). No in-panel editing.
- **Scope:** system-level (global) config only; project-level files are out.

## Architecture

```
llm_usage.5m.py  ── adds one menu row ──  "Open panel"
                                             │ bash=llm_panel.py terminal=false
llm_panel.py  (new, stdlib: tkinter, json, pathlib, subprocess)
  ├─ PANEL_SOURCES: per-provider table of (section, label, path) candidates
  ├─ discovery: list_skills(dir), skill_description(SKILL.md), list_plugins(dir)
  ├─ usage: read-only view of ~/.cache/llm-usage/state.json (no fetching)
  └─ UI: sidebar (providers) + scrollable content pane (4 sections)
```

The panel re-reads everything when a provider is selected — no caching layer
of its own, no background threads. Closing the window exits the process.

## Data sources (system-level, this machine)

| Provider | Instructions | Plugins | Skills |
|---|---|---|---|
| Claude | `~/.claude/CLAUDE.md` | `~/.claude/plugins/cache/*/*` (marketplace/plugin dirs) | `~/.claude/skills/*` |
| Codex | `~/.codex/AGENTS.md` | (none known — section omitted if dir absent) | `~/.codex/skills/*` |
| Grok | `~/.grok/GROK.md` if present, else `~/.grok/config.toml` | `~/.grok/installed-plugins/*` | `~/.grok/skills/*` |
| Gemini | `~/.gemini/GEMINI.md` | `~/.gemini/extensions/*` (dirs only) | (none known — omitted) |

Rules:
- A candidate path that does not exist is silently omitted — a machine
  without a CLI just shows an empty provider ("nothing found for Codex").
- Skills: each child directory containing `SKILL.md`; show the folder name
  plus the `description:` value from the SKILL.md YAML frontmatter
  (first line, truncated ~100 chars; missing/unparsable → name only).
- Plugins: child directory names only (no metadata parsing).
- Usage: rows from the widget's cache file — per window `label`, `used_pct`,
  reset countdown, plus the cached-at age. Cache missing → "no usage data
  yet — the menu bar widget populates it".

## UI

- Window ~900×620, title "LLM Control Panel", dark-friendly ttk styling.
- Left: Listbox sidebar with provider names. Right: scrollable content pane.
- Content per provider, in order: **Usage** (text bars, e.g.
  `week  ▓▓▓▓░░░░ 54% — resets in 2d 4h`), **Instructions** (path row with
  Open button + read-only text box of file content, monospace), **Plugins**
  (one row per plugin: name + Open button), **Skills** (one row per skill:
  name — description + Open button).
- Every section header shows the source path; unreadable file → greyed
  "couldn't read <name>" row instead of content.
- First provider auto-selected on launch.

## Integration change to the widget

`llm_usage.5m.py` gains one dropdown row (above "Refresh now"):
`Open panel | bash=<python> param1=<abs path to llm_panel.py> terminal=false`
The panel path is computed from `__file__` (resolved through the symlink).

**Interpreter selection (verified on this machine):** the default `python3`
is a pyenv build with NO tkinter, so the widget picks the interpreter for
the panel via a small `panel_python()` helper checking, in order:
`/Library/Frameworks/Python.framework/Versions/3.14/bin/python3` (Tk 9.0),
`.../3.13/bin/python3` (Tk 8.6), then `/usr/bin/python3` (always present on
macOS with CLT, Tk 8.5). First existing path wins; no import-probing at
menu-render time. `llm_panel.py` itself carries a `#!/usr/bin/python3`
shebang as the safe direct-run default.

## Error handling

- All file reads wrapped; failures degrade to greyed rows, never dialogs.
- Missing tkinter (rare, non-framework Python) → print a clear message to
  stderr and exit 1; the SwiftBar row simply does nothing visible — README
  notes the requirement.
- The panel never writes anything anywhere.

## Testing

- Pure functions (`skill_description`, `list_skills`, `list_plugins`,
  usage-cache formatting) get assert tests in `test_llm_panel.py` using
  tmp-dir fixtures, same style as `test_llm_usage.py`. No Tk in tests.
- The window is verified manually by launching it (and from the SwiftBar row).

## Out of scope (YAGNI)

In-panel editing, live usage refresh, search/filter, project-level configs,
MCP server listings, per-plugin metadata, packaging as .app.
