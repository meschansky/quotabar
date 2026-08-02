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
APP_ICON = Path(__file__).resolve().parent / "assets" / "llm-usage-icon.png"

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


def app_icon_path():
    return APP_ICON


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
    try:
        app_icon = tk.PhotoImage(file=str(app_icon_path()))
        root.iconphoto(True, app_icon)
    except tk.TclError:
        app_icon = None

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
