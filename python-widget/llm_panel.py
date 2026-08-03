#!/usr/bin/python3
"""LLM Control Panel — native window showing each LLM CLI's usage,
system instructions, plugins, and skills. Launched from the SwiftBar widget.
Read-only; Open buttons jump to the real files. Stdlib only."""
import json
import subprocess
import sys
import threading
import time
from pathlib import Path

HOME = Path.home()
CACHE_FILE = HOME / ".cache" / "llm-usage" / "state.json"
HERE = Path(__file__).resolve().parent
# Brand assets sit at the repository root, shared with the native app.
ASSETS = HERE.parent / "assets"
APP_ICON = ASSETS / "llm-usage-icon.png"
RAIL_ICON = ASSETS / "llm-usage-icon-38.png"
LOGO_DIR = ASSETS / "logos"
WIDGET = HERE / "llm_usage.5m.py"

PROVIDERS = [
    {"name": "Claude", "cache_key": "fetch_claude", "badge": "C", "logo": "claude", "color": "#d97757",
     "dashboard": "https://claude.ai/settings/usage",
     "instructions": [HOME / ".claude" / "CLAUDE.md"],
     "plugins": [("Plugins", HOME / ".claude" / "plugins" / "cache", 2)],
     "skills": [HOME / ".claude" / "skills"]},
    {"name": "Codex", "cache_key": "fetch_codex", "badge": "X", "logo": "codex", "color": "#10a37f",
     "dashboard": "https://chatgpt.com/codex/settings/usage",
     "instructions": [HOME / ".codex" / "AGENTS.md"],
     "plugins": [],
     "skills": [HOME / ".codex" / "skills"]},
    {"name": "Grok", "cache_key": "fetch_grok", "badge": "Gr", "logo": "grok", "color": "#63636d",
     "dashboard": "https://grok.com",
     "instructions": [HOME / ".grok" / "GROK.md", HOME / ".grok" / "config.toml"],
     "plugins": [("Plugins", HOME / ".grok" / "installed-plugins", 1)],
     "skills": [HOME / ".grok" / "skills"]},
    {"name": "Gemini", "cache_key": "fetch_gemini", "badge": "Ge", "logo": "gemini", "color": "#4c8df6",
     "dashboard": "https://aistudio.google.com",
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


def windows_for(cache, cache_key):
    entry = cache.get(cache_key)
    return entry["data"].get("windows", []) if entry else []


def worst_pct(windows):
    return max((w["used_pct"] for w in windows), default=None)


def open_path(path):
    cmd = ["open", "-t", str(path)] if Path(path).is_file() else ["open", str(path)]
    subprocess.Popen(cmd)


def open_url(url):
    subprocess.Popen(["open", url])


# ---------- palette / gauge maths ----------

BG, RAIL_BG, CARD, LINE = "#14161c", "#181b23", "#1b1e26", "#262a33"
FG, SUB, ACCENT, TRACK = "#eceef2", "#8b8f99", "#35c4a8", "#262931"
OK, WATCH, OVER = "#4cd964", "#ffb340", "#e8483f"
THRESHOLD = 85.0
STATE_RANK = {"UNSAFE": 3, "TIGHT": 2}
SEGMENTS = 16
# Cool -> warm ramp, one entry per segment: position alone tells you the zone.
RAMP = ["#3b82f6", "#3b82f6", "#38a8e8", "#38a8e8", "#35c4a8", "#35c4a8",
        "#4fc47f", "#4fc47f", "#f5c242", "#f5c242", "#f0913a", "#f0913a",
        "#e8613c", "#e8613c", "#e8483f", "#e8483f"]
# Row accents for skill/plugin bullets, same family as the ramp.
DOTS = ["#35c4a8", "#3aa9c9", "#3b82f6", "#4fc47f", "#f5c242", "#f0913a"]


def blend(a, b, t):
    """Mix hex color a into b by fraction t (tkinter has no alpha)."""
    pa, pb = (int(a[i:i + 2], 16) for i in (1, 3, 5)), (int(b[i:i + 2], 16) for i in (1, 3, 5))
    return "#" + "".join(f"{round(x * t + y * (1 - t)):02x}" for x, y in zip(pa, pb))


def gauge_segments(pct):
    """Fill colors for the 16 gauge segments; the fractional one is dimmed."""
    filled = min(max(pct, 0), 100) / 100 * SEGMENTS
    out = []
    for i in range(SEGMENTS):
        if i + 1 <= filled:
            out.append(RAMP[i])
        elif i < filled:
            out.append(blend(RAMP[i], TRACK, filled - i))
        else:
            out.append(TRACK)
    return out


def dot_color(pct):
    if pct is None:
        return "#4a4e58"
    return OK if pct < 60 else (WATCH if pct < THRESHOLD else OVER)


def status_pill(windows, forecasts=None):
    """(text, fg, bg) summarising the tightest window. Forecast wins when known."""
    if not windows:
        return "no usage data yet", SUB, "#20232b"
    fmap = {x.get("label"): x for x in (forecasts or [])}
    w = max(windows, key=lambda w: (STATE_RANK.get(
        (fmap.get(w["label"]) or {}).get("state"), 0), w["used_pct"]))
    pct = w["used_pct"]
    f = fmap.get(w["label"])
    state = f.get("state") if f else None
    if state == "UNSAFE":
        return f"{w['label']} won't last to reset — ease off", "#ff6b60", "#2c1d1f"
    if state == "TIGHT":
        word = "tight to reset" if w.get("resets_at") else "burning steadily"
        return f"{w['label']} at {round(pct)}% — {word}", WATCH, "#2a2318"
    if state == "SAFE":
        return f"{w['label']} at {round(pct)}% — on pace", OK, "#18261c"
    if pct >= THRESHOLD:
        word, fg, bg = "critical", "#ff6b60", "#2c1d1f"
    elif pct >= 60:
        word, fg, bg = "watch", WATCH, "#2a2318"
    else:
        word, fg, bg = "healthy", OK, "#18261c"
    return f"{w['label']} at {round(pct)}% — {word}", fg, bg


def forecasts_for(cache, provider_name):
    """Forecasts the widget computed for one provider (read-only)."""
    fs = cache.get("forecast", {}).get(provider_name)
    return fs if isinstance(fs, list) else []


def advisor_block(cache):
    a = cache.get("advisor")
    return a if isinstance(a, dict) else {}


def advisor_strip_text(cache, provider_name):
    """(headline, detail) for the advisor strip; empty strings when unknown."""
    a = advisor_block(cache)
    if not a:
        return "", ""
    marks = {True: "✓", False: "✗", None: "?"}
    ready = (a.get("readiness") or {}).get(provider_name) or {}
    order = ["quick fix", "feature", "long run"]
    bits = [f"{k} {marks.get(ready[k], '?')}" for k in order if k in ready]
    detail = "Ready for: " + " · ".join(bits) if bits else ""
    pace = (a.get("pace") or {}).get(provider_name) or ""
    if pace:
        detail = f"{detail}  ·  {pace}" if detail else pace
    return a.get("recommend") or "", detail


VERDICT_COLOURS = {"cancel": "#ff6b60", "downgrade": WATCH, "keep": OK,
                   "upgrade": "#8ec5ff", "unknown": SUB}


def subscription_summary(row):
    """(VERDICT, colour, one-line detail) for one subscription report row."""
    v = row.get("verdict", "unknown")
    colour = VERDICT_COLOURS.get(v, SUB)
    cost = row.get("monthly_cost")
    cur = row.get("currency") or ""
    price = f"{cost} {cur}".strip() if cost is not None else None
    if v == "unknown":
        return "UNKNOWN", colour, (
            f"{row.get('periods', 0)} full period(s) recorded — needs more data")
    peak, avg = row.get("peak"), row.get("avg")
    base = (f"peak {round(peak)}% · avg {round(avg)}% over "
            f"{row['periods']} periods") if peak is not None else "no periods yet"
    if v == "cancel":
        extra = f" — cancelling saves {price}/mo" if price else " — barely used"
        return "CANCEL", colour, base + extra
    if v == "downgrade":
        extra = f" — currently {price}/mo, a cheaper tier likely fits" if price \
            else " — a cheaper tier likely fits"
        return "DOWNGRADE", colour, base + extra
    if v == "upgrade":
        return "UPGRADE", colour, base + " — you hit the ceiling"
    extra = f" — {price}/mo looks right" if price else " — well matched"
    return "KEEP", colour, base + extra


def coach_parts(f):
    """(headline, pace) — split so each fits a narrow gauge card."""
    if f.get("state") == "GATHERING":
        return "gathering data…", ""
    rate = f.get("rate") or 0.0
    pace = "no meaningful burn" if rate < 0.05 else f"{rate:.1f}%/h now"
    if f.get("safe_rate") is not None:
        pace += f" · safe ≤{f['safe_rate']:.1f}%/h"
    if f.get("state") == "SAFE" and f.get("spare_pct") is not None:
        head = f"lasts to reset with {round(f['spare_pct'])}% spare"
    elif f.get("state") == "UNSAFE" and f.get("lead_time"):
        head = (f"empty in ~{fmt_countdown(f['empty_in'])} — "
                f"{fmt_countdown(f['lead_time'])} before reset")
    elif f.get("empty_in") is not None:
        head = f"empty in ~{fmt_countdown(f['empty_in'])}"
    else:
        head = "on pace"
    return head, pace


def other_providers(cache, cache_key):
    """[(index, provider, worst_pct|None)] for every provider but the selected one."""
    return [(i, p, worst_pct(windows_for(cache, p["cache_key"])))
            for i, p in enumerate(PROVIDERS) if p["cache_key"] != cache_key]


def cache_age(cache):
    ts = [e["ts"] for e in cache.values() if isinstance(e, dict) and "ts" in e]
    return time.time() - max(ts) if ts else None


# ---------- UI ----------

F = "Helvetica Neue"
TITLE = (F, 27, "bold")
H2 = (F, 13, "bold")
BODY = (F, 12)
BODY_B = (F, 12, "bold")
SMALL = (F, 11)
SMALL_B = (F, 11, "bold")
TINY_B = (F, 10, "bold")
BIG = (F, 40, "bold")
MONO = ("Menlo", 11)


def _round_rect(c, x0, y0, x1, y1, r, **kw):
    """Rounded rectangle on a Canvas — smoothed polygon, the only way in Tk."""
    pts = [x0 + r, y0, x1 - r, y0, x1, y0, x1, y0 + r, x1, y1 - r, x1, y1,
           x1 - r, y1, x0 + r, y1, x0, y1, x0, y1 - r, x0, y0 + r, x0, y0]
    return c.create_polygon(pts, smooth=True, **kw)


def main(smoke=False):
    """smoke=True builds every provider's view once and exits — used by the tests."""
    import tkinter as tk

    state = {"idx": 0, "cache": load_usage_cache(), "busy": False}
    scrollers = []

    root = tk.Tk()
    root.title("LLM Control Panel")
    root.geometry("920x640")
    root.minsize(820, 560)
    root.configure(bg=BG)
    images = {}
    sources = [("app", APP_ICON), ("rail", RAIL_ICON)]
    for p in PROVIDERS:
        sources.append((f"logo26:{p['logo']}", LOGO_DIR / f"{p['logo']}-26.png"))
        sources.append((f"logo14:{p['logo']}", LOGO_DIR / f"{p['logo']}-14.png"))
    for key, path in sources:
        try:
            images[key] = tk.PhotoImage(file=str(path))
        except tk.TclError:
            pass
    if "app" in images:
        root.iconphoto(True, images["app"])

    def chip(parent, text, command, fg=FG, bg="#232732", hover="#2e3340", font=SMALL_B):
        lbl = tk.Label(parent, text=text, bg=bg, fg=fg, font=font,
                       padx=11, pady=4, cursor="pointinghand")
        lbl.bind("<Button-1>", lambda e: command())
        lbl.bind("<Enter>", lambda e: lbl.configure(bg=hover))
        lbl.bind("<Leave>", lambda e: lbl.configure(bg=bg))
        return lbl

    def card(parent, title, action_text=None, action=None):
        f = tk.Frame(parent, bg=CARD, highlightbackground=LINE, highlightthickness=1)
        hdr = tk.Frame(f, bg=CARD)
        hdr.pack(fill="x", padx=16, pady=(11, 0))
        tk.Label(hdr, text=title, font=H2, bg=CARD, fg=FG).pack(side="left")
        if action_text:
            a = tk.Label(hdr, text=action_text, font=SMALL_B, bg=CARD, fg=ACCENT,
                         cursor="pointinghand" if action else "")
            a.pack(side="right")
            if action:
                a.bind("<Button-1>", lambda e: action())
        return f

    def scroller(parent):
        holder = tk.Frame(parent, bg=CARD)
        holder.pack(fill="both", expand=True, padx=8, pady=(4, 10))
        c = tk.Canvas(holder, bg=CARD, highlightthickness=0)
        sb = tk.Scrollbar(holder, orient="vertical", command=c.yview, width=11)
        c.configure(yscrollcommand=sb.set)
        sb.pack(side="right", fill="y")
        c.pack(side="left", fill="both", expand=True)
        inner = tk.Frame(c, bg=CARD)
        wid = c.create_window((0, 0), window=inner, anchor="nw")
        inner.bind("<Configure>", lambda e: c.configure(scrollregion=c.bbox("all")))
        c.bind("<Configure>", lambda e: c.itemconfigure(wid, width=e.width))
        scrollers.append(c)
        return inner

    def on_wheel(e):
        w = root.winfo_containing(e.x_root, e.y_root)
        while w is not None:
            if w in scrollers:
                w.yview_scroll(-1 if e.delta > 0 else 1, "units")
                return
            w = w.master
    root.bind_all("<MouseWheel>", on_wheel)

    # ----- left rail -----
    rail = tk.Canvas(root, width=84, bg=RAIL_BG, highlightthickness=0)
    rail.pack(side="left", fill="y")
    body = tk.Frame(root, bg=BG)
    body.pack(side="left", fill="both", expand=True, padx=(22, 26), pady=(18, 16))

    def draw_rail():
        rail.delete("all")
        if "rail" in images:
            rail.create_image(42, 16, image=images["rail"], anchor="n")
        y = 74
        for i, p in enumerate(PROVIDERS):
            sel, tag = i == state["idx"], f"tile{i}"
            _round_rect(rail, 20, y, 64, y + 44, 13,
                        fill=p["color"] if sel else "#22262f", outline="", tags=tag)
            logo = images.get(f"logo26:{p['logo']}")
            if logo:
                rail.create_image(42, y + 22, image=logo, tags=tag)
            else:
                rail.create_text(42, y + 22, text=p["badge"], font=(F, 15, "bold"),
                                 fill="#ffffff" if sel else SUB, tags=tag)
            rail.create_oval(58, y + 38, 70, y + 50, width=2.5, outline=RAIL_BG, tags=tag,
                             fill=dot_color(worst_pct(windows_for(state["cache"], p["cache_key"]))))
            rail.tag_bind(tag, "<Button-1>", lambda e, i=i: select(i))
            y += 54
        ridx = len(PROVIDERS)
        sel = state["idx"] == ridx
        _round_rect(rail, 20, y, 64, y + 44, 13,
                    fill="#35c4a8" if sel else "#22262f", outline="", tags="tilereport")
        rail.create_text(42, y + 22, text="$", font=(F, 17, "bold"),
                         fill="#ffffff" if sel else SUB, tags="tilereport")
        rail.tag_bind("tilereport", "<Button-1>", lambda e: select(ridx))

    def draw_gauge(c, pct):
        c.delete("all")
        w = c.winfo_width()
        if w < 40:
            return
        top, h, gap = 15, 14, 3
        seg = (w - gap * (SEGMENTS - 1)) / SEGMENTS
        for i, col in enumerate(gauge_segments(pct)):
            x = i * (seg + gap)
            _round_rect(c, x, top, x + seg, top + h, 4, fill=col, outline="")
        mx = w * THRESHOLD / 100
        c.create_line(mx, top - 5, mx, top + h + 5, fill="#b8342d", width=2)
        c.create_text(mx, top - 9, text="85%", fill="#c94b42", font=(F, 9, "bold"))

    def gauge_card(parent, w, wf=None):
        f = tk.Frame(parent, bg=CARD, highlightbackground=LINE, highlightthickness=1)
        top = tk.Frame(f, bg=CARD)
        top.pack(fill="x", padx=18, pady=(13, 0))
        tk.Label(top, text=f"{w['label'].upper()} WINDOW", font=SMALL_B,
                 bg=CARD, fg=SUB).pack(side="left")
        if w.get("resets_at"):
            row = tk.Frame(top, bg=CARD)
            row.pack(side="right")
            tk.Label(row, text=fmt_countdown(w["resets_at"] - time.time()), font=SMALL_B,
                     bg=CARD, fg=FG).pack(side="right")
            tk.Label(row, text="resets in ", font=SMALL, bg=CARD, fg=SUB).pack(side="right")
        big = tk.Frame(f, bg=CARD)
        big.pack(fill="x", padx=18)
        tk.Label(big, text=f"{round(w['used_pct'])}", font=BIG, bg=CARD, fg=FG).pack(side="left")
        tk.Label(big, text="%", font=(F, 20, "bold"), bg=CARD,
                 fg=SUB).pack(side="left", anchor="s", pady=(0, 9))
        g = tk.Canvas(f, height=34, bg=CARD, highlightthickness=0)
        g.pack(fill="x", padx=18, pady=(0, 4))
        g.bind("<Configure>", lambda e, c=g, v=w["used_pct"]: draw_gauge(c, v))
        if wf:
            head, pace = coach_parts(wf)
            tk.Label(f, text=head, font=SMALL_B, bg=CARD,
                     fg="#ff6b60" if wf.get("state") == "UNSAFE" else FG,
                     anchor="w", wraplength=300, justify="left").pack(
                         fill="x", padx=18)
            if pace:
                tk.Label(f, text=pace, font=SMALL, bg=CARD, fg=SUB, anchor="w",
                         wraplength=300, justify="left").pack(
                             fill="x", padx=18, pady=(1, 0))
            tk.Frame(f, bg=CARD, height=12).pack(fill="x")
        else:
            tk.Frame(f, bg=CARD, height=10).pack(fill="x")
        return f

    def bullet_row(parent, i, name, desc, path):
        row = tk.Frame(parent, bg=CARD)
        row.pack(fill="x", pady=1)
        tk.Frame(row, bg=DOTS[i % len(DOTS)], width=8, height=8).pack(side="left", padx=(8, 11))
        chip(row, "Open", lambda p=path: open_path(p), fg="#c6cad3",
             bg="#232732", font=SMALL_B).pack(side="right", padx=(8, 4))
        txt = tk.Frame(row, bg=CARD)
        txt.pack(side="left", fill="x", expand=True)
        tk.Label(txt, text=name, font=BODY_B, bg=CARD, fg=FG, anchor="w").pack(fill="x")
        if desc:
            tk.Label(txt, text=desc, font=SMALL, bg=CARD, fg=SUB,
                     anchor="w").pack(fill="x")

    def others_strip(parent, p, cache):
        strip = tk.Frame(parent, bg="#191c24", highlightbackground=LINE, highlightthickness=1)
        tk.Label(strip, text="OTHERS", font=TINY_B, bg="#191c24",
                 fg="#6e727c").pack(side="left", padx=(16, 20), pady=11)
        age = cache_age(cache)
        tk.Label(strip, text=f"⟳ {fmt_countdown(age)} ago" if age else "⟳ never",
                 font=SMALL, bg="#191c24", fg="#6e727c").pack(side="right", padx=16)
        for idx, other, pct in other_providers(cache, p["cache_key"]):
            item = tk.Frame(strip, bg="#191c24", cursor="pointinghand")
            item.pack(side="left", padx=(0, 20))
            small = images.get(f"logo14:{other['logo']}")
            if small:
                badge = tk.Label(item, image=small, bg=other["color"],
                                 padx=3, pady=3)
            else:
                badge = tk.Label(item, text=other["badge"], font=(F, 9, "bold"),
                                 bg=other["color"], fg="#ffffff", width=2)
            badge.pack(side="left", padx=(0, 7))
            tk.Label(item, text=other["name"], font=BODY_B, bg="#191c24",
                     fg=FG).pack(side="left", padx=(0, 8))
            col = dot_color(pct)
            mini = tk.Canvas(item, width=52, height=5, bg="#191c24", highlightthickness=0)
            mini.pack(side="left", padx=(0, 8))
            mini.create_rectangle(0, 0, 52, 5, fill="#282c36", outline="")
            if pct is not None:
                mini.create_rectangle(0, 0, 52 * min(pct, 100) / 100, 5, fill=col, outline="")
            tk.Label(item, text=f"{round(pct)}%" if pct is not None else "—",
                     font=BODY_B, bg="#191c24", fg=col).pack(side="left")
            for w in (item, badge, mini, *item.winfo_children()):
                w.bind("<Button-1>", lambda e, i=idx: select(i))
        return strip

    # ----- main pane -----
    def render_report():
        cache = state["cache"]
        head = tk.Frame(body, bg=BG)
        head.pack(fill="x")
        tk.Label(head, text="Subscriptions", font=TITLE, bg=BG, fg=FG).pack(side="left")
        chip(head, "⟳ Refreshing…" if state["busy"] else "⟳ Refresh",
             refresh).pack(side="right")
        rows = advisor_block(cache).get("subscriptions") or []
        if not rows:
            tk.Label(body, text="No completed billing periods recorded yet — "
                                "this fills in as each window resets.",
                     font=BODY, bg=BG, fg=SUB, anchor="w").pack(fill="x", pady=(18, 0))
            return
        for row in rows:
            label, colour, detail = subscription_summary(row)
            card_f = tk.Frame(body, bg=CARD, highlightbackground=LINE,
                              highlightthickness=1)
            card_f.pack(fill="x", pady=(14, 0))
            top = tk.Frame(card_f, bg=CARD)
            top.pack(fill="x", padx=16, pady=(12, 0))
            tk.Label(top, text=row["provider"], font=BODY_B, bg=CARD,
                     fg=FG).pack(side="left")
            tk.Label(top, text=label, font=SMALL_B, bg=CARD, fg=colour).pack(side="right")
            tk.Label(card_f, text=detail, font=SMALL, bg=CARD, fg=SUB, anchor="w",
                     wraplength=620, justify="left").pack(fill="x", padx=16, pady=(2, 12))
        plans = HOME / ".config" / "llm-usage" / "plans.json"
        if not plans.exists():
            tk.Label(body, text=f"Add plan prices in {plans} to see savings.",
                     font=SMALL, bg=BG, fg=SUB, anchor="w").pack(fill="x", pady=(16, 0))

    def render():
        for child in body.winfo_children():
            child.destroy()
        scrollers.clear()
        if state["idx"] >= len(PROVIDERS):
            render_report()
            return
        p = PROVIDERS[state["idx"]]
        cache = state["cache"]
        windows = windows_for(cache, p["cache_key"])

        head = tk.Frame(body, bg=BG)
        head.pack(fill="x")
        tk.Label(head, text=p["name"], font=TITLE, bg=BG, fg=FG).pack(side="left")
        fcs = forecasts_for(cache, p["name"])
        text, fg, pill_bg = status_pill(windows, fcs)
        tk.Label(head, text=text, font=SMALL_B, bg=pill_bg, fg=fg,
                 padx=10, pady=4).pack(side="left", padx=12)
        chip(head, "Dashboard ↗", lambda: open_url(p["dashboard"]),
             fg="#8ec5ff", bg="#1d2734", hover="#243347").pack(side="right")
        chip(head, "⟳ Refreshing…" if state["busy"] else "⟳ Refresh",
             refresh).pack(side="right", padx=(0, 8))

        gauges = tk.Frame(body, bg=BG)
        gauges.pack(fill="x", pady=(14, 0))
        gauges.columnconfigure((0, 1), weight=1, uniform="g")
        if windows:
            for n, w in enumerate(windows):
                wf = next((x for x in fcs if x.get("label") == w["label"]), None)
                gauge_card(gauges, w, wf).grid(
                    row=n // 2, column=n % 2, sticky="ew",
                    padx=(0, 7) if n % 2 == 0 else (7, 0),
                    pady=(14, 0) if n > 1 else (0, 0))
        else:
            note = tk.Frame(gauges, bg=CARD, highlightbackground=LINE, highlightthickness=1)
            note.grid(row=0, column=0, columnspan=2, sticky="ew")
            tk.Label(note, text="no usage data yet — the menu bar widget populates it",
                     font=BODY, bg=CARD, fg=SUB).pack(padx=18, pady=22)

        head_txt, sub_txt = advisor_strip_text(cache, p["name"])
        if head_txt or sub_txt:
            strip = tk.Frame(body, bg="#1d2734", highlightbackground=LINE,
                             highlightthickness=1)
            strip.pack(fill="x", pady=(14, 0))
            if head_txt:
                tk.Label(strip, text=head_txt, font=SMALL_B, bg="#1d2734",
                         fg="#8ec5ff", anchor="w").pack(fill="x", padx=14, pady=(7, 0))
            if sub_txt:
                tk.Label(strip, text=sub_txt, font=SMALL, bg="#1d2734", fg=SUB,
                         anchor="w").pack(fill="x", padx=14, pady=(1, 7))

        mid = tk.Frame(body, bg=BG)
        mid.pack(fill="both", expand=True, pady=(14, 0))
        mid.columnconfigure(0, weight=115, uniform="m")
        mid.columnconfigure(1, weight=100, uniform="m")
        mid.rowconfigure(0, weight=1)

        skills_root = p["skills"][0] if p["skills"] else None
        skills = list_skills(skills_root) if skills_root else []
        label = str(skills_root).replace(str(HOME), "~") + " ↗" if skills_root else "none"
        sc = card(mid, "Skills", label,
                  (lambda: open_path(skills_root)) if skills_root else None)
        sc.grid(row=0, column=0, sticky="nsew", padx=(0, 7))
        inner = scroller(sc)
        if skills:
            for i, (name, desc, path) in enumerate(skills):
                bullet_row(inner, i, name, desc, path)
        else:
            tk.Label(inner, text="none found", font=BODY, bg=CARD, fg=SUB,
                     anchor="w").pack(fill="x", padx=8, pady=4)

        right = tk.Frame(mid, bg=BG)
        right.grid(row=0, column=1, sticky="nsew", padx=(7, 0))
        ins = first_existing(p["instructions"])
        ic = card(right, "Instructions", (ins.name + " ↗") if ins else "not found",
                  (lambda: open_path(ins)) if ins else None)
        ic.pack(fill="both", expand=True)
        boxwrap = tk.Frame(ic, bg=CARD)
        boxwrap.pack(fill="both", expand=True, pady=(2, 10))
        box = tk.Text(boxwrap, bg=CARD, fg="#9aa0ab", font=MONO, borderwidth=0,
                      highlightthickness=0, wrap="word", padx=14, pady=4, height=6)
        bsb = tk.Scrollbar(boxwrap, orient="vertical", command=box.yview, width=11)
        box.configure(yscrollcommand=bsb.set)
        bsb.pack(side="right", fill="y")
        box.pack(side="left", fill="both", expand=True)
        try:
            box.insert("1.0", ins.read_text(errors="replace") if ins else
                       "no instructions file found")
        except OSError:
            box.insert("1.0", f"couldn't read {ins.name}")
        box.configure(state="disabled")

        for section_label, plug_root, depth in p["plugins"]:
            plugs = list_plugins(plug_root, depth)
            pc = card(right, section_label, f"{len(plugs)} installed ↗",
                      (lambda r=plug_root: open_path(r)) if plug_root.is_dir() else None)
            pc.pack(fill="both", expand=True, pady=(14, 0))
            pinner = scroller(pc)
            if plugs:
                for i, (name, path) in enumerate(plugs):
                    bullet_row(pinner, i, name, "", path)
            else:
                tk.Label(pinner, text="none found", font=BODY, bg=CARD, fg=SUB,
                         anchor="w").pack(fill="x", padx=8, pady=4)

        hint = cache.get("switch_hint")
        if hint:
            hb = tk.Frame(body, bg="#1d2734", highlightbackground=LINE,
                          highlightthickness=1)
            hb.pack(fill="x", pady=(14, 0))
            tk.Label(hb, text=hint, font=SMALL_B, bg="#1d2734", fg="#8ec5ff",
                     anchor="w").pack(fill="x", padx=14, pady=7)
        others_strip(body, p, cache).pack(fill="x", pady=(14, 0))

    def select(i):
        state["idx"] = i
        draw_rail()
        render()

    def refresh():
        if state["busy"]:
            return
        state["busy"] = True
        render()

        def done():
            state["busy"] = False
            state["cache"] = load_usage_cache()
            draw_rail()
            render()

        def work():
            try:
                subprocess.run([sys.executable, str(WIDGET)],
                               capture_output=True, timeout=60)
            except Exception:
                pass
            root.after(0, done)
        threading.Thread(target=work, daemon=True).start()

    draw_rail()
    render()
    if smoke:
        for i in range(len(PROVIDERS)):
            select(i)   # no root.update(): Apple's stock Tk 8.5 hangs pumping events headlessly
        root.destroy()
        return
    root.mainloop()


if __name__ == "__main__":
    main()
