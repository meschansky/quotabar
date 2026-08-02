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
