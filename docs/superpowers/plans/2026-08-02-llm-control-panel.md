# LLM Control Panel Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A native tkinter window, launched from the SwiftBar usage widget, showing per LLM CLI (Claude/Codex/Grok/Gemini): usage, system instructions file, plugins, and skills — with open-in-editor actions.

**Architecture:** One new stdlib-only file `llm_panel.py` (pure discovery/parsing functions + tkinter UI), one small integration edit to `llm_usage.5m.py` (interpreter picker + "Open panel" menu row). Usage is read from the widget's existing cache file; the panel fetches nothing and writes nothing.

**Tech Stack:** Python stdlib only (`tkinter`, `json`, `pathlib`, `subprocess`, `time`). Assert-style tests runnable via `python3 test_llm_panel.py`.

## Global Constraints

- Stdlib only; no pip installs. `llm_panel.py` shebang is `#!/usr/bin/python3` (Apple CLT Python — always has tkinter). The default `python3` on this machine is a pyenv build WITHOUT tkinter — never rely on it for the panel; tests of pure functions may run under any `python3`.
- The panel is read-only: it never writes any file, cache, or preference. Open actions use `subprocess.Popen(["open", "-t", <file>])` for files and `subprocess.Popen(["open", <dir>])` for folders.
- All file reads wrapped; failures degrade to greyed "couldn't read …" rows, never dialogs or crashes. A missing candidate path is silently omitted.
- System-level (global) config only — no project-level files.
- Commit identity `bbastia <biswajitbastia2@gmail.com>`, plain messages, no AI attribution trailers.
- Spec: `docs/superpowers/specs/2026-08-02-llm-control-panel-design.md`.
- Verified on this machine (2026-08-02): Claude plugins live at `~/.claude/plugins/cache/<marketplace>/<plugin>` (two levels); SKILL.md frontmatter `description:` is either inline or a folded scalar (`description: >` followed by indented lines); Gemini `~/.gemini/extensions/` contains both dirs and stray files (list dirs only); usage cache is `~/.cache/llm-usage/state.json` shaped `{"fetch_claude": {"data": {"name","windows":[{"label","used_pct","resets_at"}],"status","detail"}, "ts": epoch}, ...}`.

**Grok Build delegation:** Task 1 (pure functions + tests, complete code below) is suitable for delegation. Tasks 2–3 stay inline (GUI verification, SwiftBar integration).

---

### Task 1: Discovery and parsing core — *delegable to Grok Build*

**Files:**
- Create: `llm_panel.py` (constants + pure functions only; UI comes in Task 2)
- Create: `test_llm_panel.py`

**Interfaces:**
- Produces (Task 2 relies on these exact names):
  - `PROVIDERS: list[dict]` — each `{"name": str, "cache_key": str, "instructions": [Path], "plugins": [(section_label, Path, depth)], "skills": [Path]}`
  - `skill_description(path) -> str` — description from SKILL.md frontmatter (inline or folded), truncated to 100 chars with `…`.
  - `list_skills(root: Path) -> list[tuple[str, str, Path]]` — sorted (name, description, skill_dir) for children containing SKILL.md.
  - `list_plugins(root: Path, depth: int) -> list[tuple[str, Path]]` — sorted (display_name, dir); depth 1 = child dirs, depth 2 = `parent/child` pairs.
  - `first_existing(paths: list[Path]) -> Path | None`
  - `usage_lines(cache: dict, cache_key: str) -> list[str]` — rendered usage rows.
  - `fmt_countdown(seconds) -> str` and `bar(pct) -> str` — small local copies (deliberate ~15-line duplication from llm_usage.5m.py: importing from a dotted filename needs importlib gymnastics that aren't worth it in a GUI entry point).

- [ ] **Step 1: Write the failing tests**

```python
#!/usr/bin/env python3
"""Assert-based tests for llm_panel pure logic. Run: python3 test_llm_panel.py"""
import importlib.util
import json
import tempfile
import time
from pathlib import Path

spec = importlib.util.spec_from_file_location("llm_panel", Path(__file__).parent / "llm_panel.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


def _write(p, text):
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text)


def test_skill_description_inline():
    with tempfile.TemporaryDirectory() as td:
        f = Path(td) / "SKILL.md"
        _write(f, "---\nname: x\ndescription: Does a thing well.\n---\nbody\n")
        assert m.skill_description(f) == "Does a thing well."


def test_skill_description_folded_and_truncated():
    with tempfile.TemporaryDirectory() as td:
        f = Path(td) / "SKILL.md"
        _write(f, "---\nname: x\ndescription: >\n  " + "long " * 40 + "\n  tail\nlicense: MIT\n---\n")
        d = m.skill_description(f)
        assert d.startswith("long long") and d.endswith("…") and len(d) == 101


def test_skill_description_missing_or_malformed():
    with tempfile.TemporaryDirectory() as td:
        f = Path(td) / "SKILL.md"
        _write(f, "no frontmatter here\n")
        assert m.skill_description(f) == ""
        assert m.skill_description(Path(td) / "absent.md") == ""


def test_list_skills():
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        _write(root / "beta" / "SKILL.md", "---\ndescription: B skill.\n---\n")
        _write(root / "alpha" / "SKILL.md", "---\ndescription: A skill.\n---\n")
        (root / "not-a-skill").mkdir()
        (root / "loose-file.md").write_text("x")
        out = m.list_skills(root)
        assert [(n, d) for n, d, _ in out] == [("alpha", "A skill."), ("beta", "B skill.")]
        assert m.list_skills(root / "nope") == []


def test_list_plugins_depths():
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "market1" / "plugA").mkdir(parents=True)
        (root / "market1" / "plugB").mkdir()
        (root / "market2" / "plugC").mkdir(parents=True)
        (root / "stray.json").write_text("{}")
        d2 = m.list_plugins(root, 2)
        assert [n for n, _ in d2] == ["market1/plugA", "market1/plugB", "market2/plugC"]
        d1 = m.list_plugins(root / "market1", 1)
        assert [n for n, _ in d1] == ["plugA", "plugB"]
        assert m.list_plugins(root / "nope", 1) == []


def test_first_existing():
    with tempfile.TemporaryDirectory() as td:
        real = Path(td) / "real.md"
        real.write_text("x")
        assert m.first_existing([Path(td) / "no.md", real]) == real
        assert m.first_existing([Path(td) / "no.md"]) is None


def test_usage_lines():
    now = time.time()
    cache = {"fetch_claude": {"ts": now - 120, "data": {
        "name": "Claude", "status": "ok", "detail": "",
        "windows": [{"label": "week", "used_pct": 54.0, "resets_at": now + 2 * 86400 + 4 * 3600}]}}}
    lines = m.usage_lines(cache, "fetch_claude")
    assert any("week" in l and "54%" in l and "2d 4h" in l for l in lines)
    assert m.usage_lines({}, "fetch_grok") == ["no usage data yet — the menu bar widget populates it"]


if __name__ == "__main__":
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("all tests passed")
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `python3 test_llm_panel.py`
Expected: FAIL (llm_panel.py missing).

- [ ] **Step 3: Implement the core**

```python
#!/usr/bin/python3
"""LLM Control Panel — native window showing each LLM CLI's usage,
system instructions, plugins, and skills. Launched from the SwiftBar widget.
Read-only; Open buttons jump to the real files. Stdlib only."""
import json
import subprocess
import time
from pathlib import Path

HOME = Path.home()
CACHE_FILE = HOME / ".cache" / "llm-usage" / "state.json"

PROVIDERS = [
    {"name": "Claude", "cache_key": "fetch_claude",
     "instructions": [HOME / ".claude" / "CLAUDE.md"],
     "plugins": [("Plugins", HOME / ".claude" / "plugins" / "cache", 2)],
     "skills": [HOME / ".claude" / "skills"]},
    {"name": "Codex", "cache_key": "fetch_codex",
     "instructions": [HOME / ".codex" / "AGENTS.md"],
     "plugins": [],
     "skills": [HOME / ".codex" / "skills"]},
    {"name": "Grok", "cache_key": "fetch_grok",
     "instructions": [HOME / ".grok" / "GROK.md", HOME / ".grok" / "config.toml"],
     "plugins": [("Plugins", HOME / ".grok" / "installed-plugins", 1)],
     "skills": [HOME / ".grok" / "skills"]},
    {"name": "Gemini", "cache_key": "fetch_gemini",
     "instructions": [HOME / ".gemini" / "GEMINI.md"],
     "plugins": [("Extensions", HOME / ".gemini" / "extensions", 1)],
     "skills": []},
]

# Small local copies from llm_usage.5m.py — importing from a dotted filename
# needs importlib gymnastics that aren't worth it in a GUI entry point.

def fmt_countdown(seconds):
    s = int(seconds)
    if s <= 0:
        return "now"
    d, s = divmod(s, 86400)
    h, s = divmod(s, 3600)
    mn = s // 60
    if d:
        return f"{d}d {h}h"
    if h:
        return f"{h}h {mn}m"
    return f"{mn}m"


def bar(pct):
    filled = round(min(max(pct, 0), 100) / 100 * 8)
    return "▓" * filled + "░" * (8 - filled)


def first_existing(paths):
    for p in paths:
        if Path(p).exists():
            return Path(p)
    return None


def skill_description(path):
    try:
        lines = Path(path).read_text(errors="replace").splitlines()
    except OSError:
        return ""
    if not lines or lines[0].strip() != "---":
        return ""
    desc, folded = "", False
    for line in lines[1:]:
        if line.strip() == "---":
            break
        if folded:
            if line.startswith((" ", "\t")):
                desc += " " + line.strip()
                continue
            break
        if line.startswith("description:"):
            val = line.split(":", 1)[1].strip()
            if val in ("", ">", "|", ">-", "|-"):
                folded = True
            else:
                desc = val
                break
    desc = desc.strip()
    return desc[:100] + "…" if len(desc) > 100 else desc


def list_skills(root):
    root = Path(root)
    if not root.is_dir():
        return []
    out = []
    for child in sorted(root.iterdir()):
        md = child / "SKILL.md"
        if child.is_dir() and md.exists():
            out.append((child.name, skill_description(md), child))
    return out


def list_plugins(root, depth):
    root = Path(root)
    if not root.is_dir():
        return []
    out = []
    if depth == 1:
        out = [(c.name, c) for c in sorted(root.iterdir()) if c.is_dir()]
    else:
        for market in sorted(root.iterdir()):
            if market.is_dir():
                out.extend((f"{market.name}/{c.name}", c)
                           for c in sorted(market.iterdir()) if c.is_dir())
    return out


def load_usage_cache():
    try:
        return json.loads(CACHE_FILE.read_text())
    except Exception:
        return {}


def usage_lines(cache, cache_key):
    entry = cache.get(cache_key)
    if not entry:
        return ["no usage data yet — the menu bar widget populates it"]
    now = time.time()
    lines = []
    for w in entry["data"].get("windows", []):
        left = f" — resets in {fmt_countdown(w['resets_at'] - now)}" if w.get("resets_at") else ""
        lines.append(f"{w['label']:<6} {bar(w['used_pct'])} {round(w['used_pct'])}%{left}")
    detail = entry["data"].get("detail")
    if detail:
        lines.append(detail)
    lines.append(f"cached {fmt_countdown(now - entry['ts'])} ago")
    return lines or ["no windows reported"]


def open_path(path):
    cmd = ["open", "-t", str(path)] if Path(path).is_file() else ["open", str(path)]
    subprocess.Popen(cmd)
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `python3 test_llm_panel.py`
Expected: `all tests passed` (7 tests).

- [ ] **Step 5: Commit**

```bash
git add llm_panel.py test_llm_panel.py
git commit -m "Add control panel discovery and parsing core"
```

---

### Task 2: tkinter window

**Files:**
- Modify: `llm_panel.py` (append UI code + main)

**Interfaces:**
- Consumes: everything Task 1 produced, exact names above.
- Produces: `main()` — builds and runs the window; script runnable via `/usr/bin/python3 llm_panel.py`.

- [ ] **Step 1: Append the UI implementation**

```python
# ---------- UI ----------

BG, FG, SUB, ACCENT = "#1e1e1e", "#e8e8e8", "#9a9a9a", "#4a9eff"
MONO = ("Menlo", 12)
BODY = ("Helvetica", 13)
H1 = ("Helvetica", 15, "bold")


def main():
    import tkinter as tk

    root = tk.Tk()
    root.title("LLM Control Panel")
    root.geometry("920x640")
    root.configure(bg=BG)

    sidebar = tk.Listbox(root, width=16, bg="#252525", fg=FG, font=BODY,
                         borderwidth=0, highlightthickness=0,
                         selectbackground=ACCENT, exportselection=False)
    sidebar.pack(side="left", fill="y", padx=(8, 0), pady=8)
    for p in PROVIDERS:
        sidebar.insert("end", f"  {p['name']}")

    canvas = tk.Canvas(root, bg=BG, borderwidth=0, highlightthickness=0)
    scroll = tk.Scrollbar(root, orient="vertical", command=canvas.yview)
    content = tk.Frame(canvas, bg=BG)
    content_id = canvas.create_window((0, 0), window=content, anchor="nw")
    canvas.configure(yscrollcommand=scroll.set)
    scroll.pack(side="right", fill="y")
    canvas.pack(side="left", fill="both", expand=True, padx=8, pady=8)
    content.bind("<Configure>", lambda e: canvas.configure(scrollregion=canvas.bbox("all")))
    canvas.bind("<Configure>", lambda e: canvas.itemconfigure(content_id, width=e.width))

    def add_header(text, path=None):
        row = tk.Frame(content, bg=BG)
        row.pack(fill="x", pady=(14, 2), padx=6)
        tk.Label(row, text=text, font=H1, bg=BG, fg=FG).pack(side="left")
        if path is not None:
            tk.Button(row, text="Open", font=BODY, highlightbackground=BG,
                      command=lambda p=path: open_path(p)).pack(side="right")
            tk.Label(row, text=str(path).replace(str(HOME), "~"), font=BODY,
                     bg=BG, fg=SUB).pack(side="right", padx=8)

    def add_row(name, desc, path):
        row = tk.Frame(content, bg=BG)
        row.pack(fill="x", padx=18, pady=1)
        tk.Button(row, text="Open", font=BODY, highlightbackground=BG,
                  command=lambda p=path: open_path(p)).pack(side="right")
        label = name if not desc else f"{name} — {desc}"
        tk.Label(row, text=label, font=BODY, bg=BG, fg=FG, anchor="w",
                 justify="left", wraplength=640).pack(side="left", fill="x")

    def add_note(text):
        tk.Label(content, text=text, font=BODY, bg=BG, fg=SUB,
                 anchor="w").pack(fill="x", padx=18, pady=1)

    def show_provider(idx):
        for child in content.winfo_children():
            child.destroy()
        p = PROVIDERS[idx]
        cache = load_usage_cache()

        add_header("Usage")
        for line in usage_lines(cache, p["cache_key"]):
            tk.Label(content, text=line, font=MONO, bg=BG, fg=FG,
                     anchor="w").pack(fill="x", padx=18)

        ins = first_existing(p["instructions"])
        if ins:
            add_header("Instructions", ins)
            box = tk.Text(content, height=14, font=MONO, bg="#252525", fg=FG,
                          borderwidth=0, highlightthickness=0, wrap="word")
            try:
                box.insert("1.0", ins.read_text(errors="replace"))
            except OSError:
                box.insert("1.0", f"couldn't read {ins.name}")
            box.configure(state="disabled")
            box.pack(fill="x", padx=18, pady=(2, 0))
        else:
            add_header("Instructions")
            add_note("no instructions file found")

        for section_label, plug_root, depth in p["plugins"]:
            add_header(section_label, plug_root if plug_root.is_dir() else None)
            plugins = list_plugins(plug_root, depth)
            if plugins:
                for name, path in plugins:
                    add_row(name, "", path)
            else:
                add_note("none found")

        for skills_root in p["skills"]:
            add_header("Skills", skills_root if skills_root.is_dir() else None)
            skills = list_skills(skills_root)
            if skills:
                for name, desc, path in skills:
                    add_row(name, desc, path)
            else:
                add_note("none found")
        if not p["skills"]:
            add_header("Skills")
            add_note("no skills directory for this CLI")
        canvas.yview_moveto(0)

    sidebar.bind("<<ListboxSelect>>",
                 lambda e: sidebar.curselection() and show_provider(sidebar.curselection()[0]))
    sidebar.selection_set(0)
    show_provider(0)
    root.mainloop()


if __name__ == "__main__":
    main()
```

- [ ] **Step 2: Run pure-function tests still pass**

Run: `python3 test_llm_panel.py`
Expected: `all tests passed` (importing the module must not start Tk — `main()` only runs under `__main__`, and `import tkinter` lives inside `main()` so the pyenv test python never needs Tk).

- [ ] **Step 3: Launch and verify manually**

Run: `/usr/bin/python3 llm_panel.py`
Expected: window opens; sidebar shows Claude/Codex/Grok/Gemini; Claude selected by default with usage rows, CLAUDE.md content, plugin list (marketplace/plugin names), skills with descriptions; clicking a provider switches content; an Open button opens the file in the default editor. Close the window — process exits. Also try `/Library/Frameworks/Python.framework/Versions/3.14/bin/python3 llm_panel.py` (Tk 9.0 — the interpreter the widget will prefer).

- [ ] **Step 4: Commit**

```bash
git add llm_panel.py
git commit -m "Add tkinter control panel window"
```

---

### Task 3: Widget integration + README

**Files:**
- Modify: `llm_usage.5m.py` (add `panel_python()`, `PANEL_CANDIDATES`, menu row in `render()`)
- Modify: `test_llm_usage.py` (extend `test_render_smoke`)
- Modify: `README.md`

**Interfaces:**
- Consumes: `llm_panel.py` from Tasks 1–2 (must sit next to `llm_usage.5m.py` in the repo; the SwiftBar symlink resolves back to the repo via `Path(__file__).resolve()`).
- Produces: "Open panel" row in the SwiftBar dropdown.

- [ ] **Step 1: Extend the render test (failing first)**

Add to `test_render_smoke` in `test_llm_usage.py`, before the final assert:

```python
    assert "Open panel | bash=" in out
    assert "param1=" in out and "llm_panel.py" in out and "terminal=false" in out
```

Run: `python3 test_llm_usage.py` — expected FAIL on the new asserts.

- [ ] **Step 2: Implement in llm_usage.5m.py**

Add near the other constants:

```python
PANEL_CANDIDATES = [
    "/Library/Frameworks/Python.framework/Versions/3.14/bin/python3",
    "/Library/Frameworks/Python.framework/Versions/3.13/bin/python3",
    "/usr/bin/python3",
]


def panel_python():
    for p in PANEL_CANDIDATES:
        if os.path.exists(p):
            return p
    return "/usr/bin/python3"
```

In `render()`, replace the footer block

```python
    lines.append("---")
    lines.append("Refresh now | refresh=true")
```

with

```python
    lines.append("---")
    panel = Path(__file__).resolve().parent / "llm_panel.py"
    lines.append(f"Open panel | bash={panel_python()} param1={panel} terminal=false")
    lines.append("Refresh now | refresh=true")
```

- [ ] **Step 3: Run both suites and live check**

Run: `python3 test_llm_usage.py && python3 test_llm_panel.py && ./llm_usage.5m.py | grep "Open panel"`
Expected: all tests pass; the grep shows the row with an absolute framework-python path and the repo's `llm_panel.py`.

- [ ] **Step 4: Update README.md**

Append after the "Rows" section:

```markdown
## Control panel

Click **Open panel** in the dropdown for a native window showing, per CLI:
usage, the system instructions file (`CLAUDE.md`, `AGENTS.md`, `GEMINI.md`,
Grok's `config.toml`), installed plugins, and skills with descriptions —
each with an Open button that jumps to the real file. Read-only.

The panel needs a Python with tkinter; the widget picks python.org
3.14/3.13 if installed, else Apple's `/usr/bin/python3`.
```

- [ ] **Step 5: Verify from SwiftBar and commit**

Refresh SwiftBar (`open -g "swiftbar://refreshallplugins"`), click ⚡ → Open panel; the window must appear. Then:

```bash
git add llm_usage.5m.py test_llm_usage.py README.md
git commit -m "Launch control panel from widget dropdown"
```

---

## Self-Review Notes

- **Spec coverage:** PROVIDERS table incl. Grok GROK.md→config.toml fallback (T1); folded-frontmatter parsing (T1); usage from cache with age (T1); window layout, sections, Open buttons, greyed fallbacks, first-provider autoselect (T2); interpreter picker with exact spec paths + menu row via resolved `__file__` (T3); README (T3). Read-only guarantee: only `open_path` spawns anything; nothing writes.
- **Type consistency:** `list_skills` → (name, desc, Path) consumed as such in T2; `list_plugins` → (name, Path); `usage_lines` → list[str]; `panel_python()` returns str path.
- **Deliberate duplication:** `fmt_countdown`/`bar` copied into llm_panel.py with a comment — documented in T1 interface notes.
