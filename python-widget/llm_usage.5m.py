#!/usr/bin/env python3
# <bitbar.title>LLM Usage</bitbar.title>
# <swiftbar.hideRunInTerminal>true</swiftbar.hideRunInTerminal>
"""SwiftBar plugin: usage-limit percentages for LLM subscriptions.
Standalone: ./llm_usage.5m.py  |  machine-readable: ./llm_usage.5m.py --json
"""
import base64
import json
import os
import subprocess
import sys
import time
import urllib.request
from datetime import datetime, timezone, timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import llm_advisor

CACHE_DIR = Path.home() / ".cache" / "llm-usage"
CACHE_FILE = CACHE_DIR / "state.json"
HISTORY_FILE = CACHE_DIR / "history.jsonl"
HISTORY_KEEP_DAYS = 14
LOOKBACK_BY_LABEL = {"5h": 90 * 60, "week": 24 * 3600, "opus": 24 * 3600}
DEFAULT_LOOKBACK = 6 * 3600
MIN_SPAN_SECONDS = 15 * 60  # a slope measured over less than this is noise
TIGHT_MARGIN_SECONDS = 30 * 60
RESET_ADVANCE_SECONDS = 60  # resets_at jitters sub-second between fetches
RESET_MATCH_SECONDS = 300   # same period if reset times are within 5 minutes
COACH_KEEP_SECONDS = 86400  # forget coach entries a day past their reset
WARN_PCT = 90          # notify once when a window crosses this
REARM_PCT = 85         # ...re-arm only after dropping below this (wobble guard)
SWITCH_HOT_PCT = 85    # "this provider is nearly out"
SWITCH_COOL_PCT = 40   # "...that one has room"
IDLE_RATE = 0.05
# Brand assets sit at the repository root, shared with the native app.
ASSETS = Path(__file__).resolve().parent.parent / "assets"
MENUBAR_ICON = ASSETS / "llm-usage-menubar-template.png"
LOGO_DIR = ASSETS / "logos"
TIMEOUT = 8
DASHBOARDS = [
    ("Claude", "https://claude.ai/settings/usage"),
    ("Codex", "https://chatgpt.com/codex/settings/usage"),
    ("Grok", "https://grok.com"),
    ("Gemini", "https://aistudio.google.com"),
]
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

# ---------- generic helpers ----------

def http_json(url, headers, data=None, method=None):
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=TIMEOUT) as r:
        return json.load(r)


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


def color_for(pct):
    if pct < 60:
        return "green"
    if pct <= 85:
        return "orange"
    return "red"


def bar(pct):
    filled = round(min(max(pct, 0), 100) / 100 * 8)
    return "▓" * filled + "░" * (8 - filled)


def iso_to_epoch(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def worst_pct(providers):
    pcts = [w["used_pct"] for p in providers if p["status"] in ("ok", "stale")
            for w in p["windows"]]
    return max(pcts) if pcts else None


def menu_icon_base64():
    try:
        return base64.b64encode(MENUBAR_ICON.read_bytes()).decode("ascii")
    except OSError:
        return None


def provider_icon(name):
    """base64 of a provider's 14px logo for SwiftBar's image= param, or None."""
    try:
        return base64.b64encode(
            (LOGO_DIR / f"{name.lower()}-14.png").read_bytes()).decode("ascii")
    except OSError:
        return None

# ---------- cache ----------

def load_cache():
    try:
        return json.loads(CACHE_FILE.read_text())
    except Exception:
        return {}


def save_cache(cache):
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    tmp = CACHE_FILE.with_suffix(".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(json.dumps(cache))
    os.replace(tmp, CACHE_FILE)


def append_history(providers, now):
    """One JSONL line per window per tick. Best-effort; never breaks a tick."""
    rows = [{"ts": now, "provider": p["name"], "label": w["label"],
             "used_pct": w["used_pct"], "resets_at": w.get("resets_at")}
            for p in providers if p["status"] in ("ok", "stale")
            for w in p.get("windows", [])]
    if not rows:
        return
    try:
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
        with open(HISTORY_FILE, "a") as f:
            for r in rows:
                f.write(json.dumps(r) + "\n")
    except OSError:
        pass


def load_history():
    """All valid history rows, oldest first. Malformed lines are skipped."""
    try:
        lines = HISTORY_FILE.read_text(errors="replace").splitlines()
    except OSError:
        return []
    rows = []
    for line in lines:
        try:
            r = json.loads(line)
            if {"ts", "provider", "label", "used_pct"} <= set(r):
                rows.append(r)
        except Exception:
            continue
    return rows


def samples_for(history, provider, label):
    """Rows for one window, oldest first."""
    return sorted((r for r in history
                   if r["provider"] == provider and r["label"] == label),
                  key=lambda r: r["ts"])


def maybe_prune_history(cache, now, keep_days=HISTORY_KEEP_DAYS):
    """Drop rows older than keep_days. Rewrites at most once a day."""
    last = cache.get("history_last_prune", 0)
    if now - last < 86400:
        return
    cache["history_last_prune"] = now
    rows = [r for r in load_history() if r["ts"] >= now - keep_days * 86400]
    try:
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
        tmp = HISTORY_FILE.with_suffix(".tmp")
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            for r in rows:
                f.write(json.dumps(r) + "\n")
        os.replace(tmp, HISTORY_FILE)
    except OSError:
        pass


# ---------- usage coach ----------

def samples_since_reset(samples, now):
    """Samples after the most recent reset: a >5pt drop, or resets_at moving on."""
    start = 0
    for i in range(1, len(samples)):
        prev, cur = samples[i - 1], samples[i]
        dropped = cur["used_pct"] < prev["used_pct"] - 5
        rolled = (prev.get("resets_at") and cur.get("resets_at")
                  and cur["resets_at"] > prev["resets_at"] + RESET_ADVANCE_SECONDS)
        if dropped or rolled:
            start = i
    return samples[start:]


def burn_rate(samples, now, label):
    """Percent-per-hour since the last reset, or None when unknowable."""
    segment = samples_since_reset(sorted(samples, key=lambda s: s["ts"]), now)
    if len(segment) < 2:
        return None
    cutoff = now - LOOKBACK_BY_LABEL.get(label, DEFAULT_LOOKBACK)
    recent = [s for s in segment if s["ts"] >= cutoff]
    if len(recent) < 2:
        recent = segment[-2:]
    lo, hi = recent[0], recent[-1]
    span = hi["ts"] - lo["ts"]
    if span < MIN_SPAN_SECONDS:  # too short to be a slope; also covers clock skew
        return None              # ponytail: wall-clock, not monotonic
    dt_hours = span / 3600
    return max((hi["used_pct"] - lo["used_pct"]) / dt_hours, 0.0)


def classify_state(margin, prev_state=None):
    """margin = seconds of slack between running empty and the reset."""
    if margin is None:
        return "GATHERING"
    if prev_state == "UNSAFE":
        return "UNSAFE" if margin <= TIGHT_MARGIN_SECONDS else "TIGHT"
    if prev_state == "SAFE":
        return "SAFE" if margin >= -TIGHT_MARGIN_SECONDS else "TIGHT"
    if margin > TIGHT_MARGIN_SECONDS:
        return "SAFE"
    if margin < -TIGHT_MARGIN_SECONDS:
        return "UNSAFE"
    return "TIGHT"


def forecast(window, samples, now, prev_state=None):
    """Burn-rate forecast for one window. All durations are seconds from now."""
    label, pct, resets_at = window["label"], window["used_pct"], window.get("resets_at")
    rate = burn_rate(samples, now, label)
    f = {"label": label, "used_pct": pct, "rate": rate, "resets_at": resets_at,
         "state": "GATHERING", "empty_in": None, "reset_in": None,
         "spare_pct": None, "lead_time": None, "safe_rate": None}
    if rate is None:
        return f
    f["empty_in"] = (100.0 - pct) / rate * 3600 if rate > 0 else None
    if resets_at is None:
        f["state"] = "SAFE" if rate < IDLE_RATE else "TIGHT"
        return f
    reset_in = resets_at - now
    f["reset_in"] = reset_in
    if reset_in > 0:
        f["safe_rate"] = (100.0 - pct) / (reset_in / 3600)
    margin = (f["empty_in"] if f["empty_in"] is not None else float("inf")) - reset_in
    f["state"] = classify_state(margin, prev_state)
    if f["state"] == "SAFE":
        f["spare_pct"] = max(0.0, 100.0 - pct - rate * max(reset_in, 0) / 3600)
    elif f["state"] == "UNSAFE" and f["empty_in"] is not None:
        lead = reset_in - f["empty_in"]
        f["lead_time"] = lead if lead > 0 else None
    return f


def coach_key(provider, f, coach=None):
    """Key for one window-period. Matches an existing key whose reset time is
    within RESET_MATCH_SECONDS — resets_at jitters between fetches, and any
    fixed rounding would just move the boundary rather than remove it."""
    prefix = f"{provider}:{f['label']}:"
    target = float(f.get("resets_at") or 0)
    for k in (coach or {}):
        if not k.startswith(prefix):
            continue
        try:
            existing = float(k[len(prefix):])
        except ValueError:
            continue
        if abs(existing - target) <= RESET_MATCH_SECONDS:
            return k
    return f"{prefix}{int(target)}"


def update_coach_state(cache, provider, f):
    """Record state, return (fire_unsafe, fire_90) — True at most once per period."""
    coach = cache.setdefault("coach", {})
    entry = coach.setdefault(coach_key(provider, f, coach),
                             {"state": None, "notified_unsafe": False,
                              "notified_90": False})
    pct, state = f["used_pct"], f["state"]
    if state != "UNSAFE":
        entry["notified_unsafe"] = False
    if pct < REARM_PCT:
        entry["notified_90"] = False
    fire_unsafe = state == "UNSAFE" and not entry["notified_unsafe"]
    fire_90 = pct >= WARN_PCT and not entry["notified_90"]
    if fire_unsafe:
        entry["notified_unsafe"] = True
    if fire_90:
        entry["notified_90"] = True
    entry["state"] = state
    return fire_unsafe, fire_90


def prune_coach(cache, now):
    """Drop coach entries whose period ended over a day ago."""
    coach = cache.get("coach")
    if not coach:
        return
    for k in list(coach):
        try:
            reset = float(k.rsplit(":", 1)[1])
        except (IndexError, ValueError):
            continue
        if reset and now - reset > COACH_KEEP_SECONDS:
            del coach[k]


def pick_switch_hint(forecasts_by_provider):
    """Suggest a provider with real measured headroom when the hottest is nearly out."""
    hot = None
    for name, fs in forecasts_by_provider.items():
        for f in fs:
            if f["state"] == "UNSAFE" or f["used_pct"] >= SWITCH_HOT_PCT:
                if hot is None or f["used_pct"] > hot[1]["used_pct"]:
                    hot = (name, f)
    if hot is None:
        return None
    hot_names = {name for name, fs in forecasts_by_provider.items()
                 if any(f["state"] == "UNSAFE" or f["used_pct"] >= SWITCH_HOT_PCT
                        for f in fs)}
    alts = [(name, f) for name, fs in forecasts_by_provider.items()
            if name not in hot_names
            for f in fs
            if f["used_pct"] < SWITCH_COOL_PCT and not f["label"].startswith("~")]
    if not alts:
        return None
    name, f = min(alts, key=lambda c: c[1]["used_pct"])
    return (f"{hot[0]} {hot[1]['label']} nearly out — "
            f"{name} {f['label']} at {round(f['used_pct'])}%")


def coach_line(f):
    """One-line coach summary: what happens at this pace, and the pace itself."""
    if f["state"] == "GATHERING":
        return "gathering data…"
    rate = f.get("rate") or 0.0
    pace = "no meaningful burn" if rate < IDLE_RATE else f"{rate:.1f}%/h now"
    if f.get("safe_rate") is not None:
        pace += f" · safe ≤{f['safe_rate']:.1f}%/h"
    if f["state"] == "SAFE" and f.get("spare_pct") is not None:
        headline = f"lasts to reset with {round(f['spare_pct'])}% spare"
    elif f["state"] == "UNSAFE" and f.get("lead_time"):
        headline = (f"empty in ~{fmt_countdown(f['empty_in'])} — "
                    f"{fmt_countdown(f['lead_time'])} before reset")
    elif f.get("empty_in") is not None:
        headline = f"empty in ~{fmt_countdown(f['empty_in'])}"
    else:
        headline = "on pace"
    return f"{headline}  ·  {pace}"


def notify(title, body):
    """Best-effort macOS notification; never breaks a tick."""
    try:
        safe = body.replace('"', "'")
        subprocess.run(["/usr/bin/osascript", "-e",
                        f'display notification "{safe}" with title "{title}"'],
                       timeout=5, capture_output=True)
    except Exception:
        pass


def build_forecasts(providers, cache, now):
    """{provider_name: [forecast, ...]} for ok/stale providers, fired notifications included."""
    history = load_history()
    coach = cache.get("coach", {})
    out = {}
    for p in providers:
        if p["status"] not in ("ok", "stale"):
            continue
        fs = []
        for w in p.get("windows", []):
            samples = samples_for(history, p["name"], w["label"])
            prev = coach.get(coach_key(p["name"], w, coach), {})
            fs.append(forecast(w, samples, now, prev.get("state")))
        if fs:
            out[p["name"]] = fs
    return out


def run_provider(fn, cache, now):
    try:
        result = fn(cache)
        if result["status"] == "ok":
            cache[fn.__name__] = {"data": result, "ts": now}
        return result
    except Exception as e:
        entry = cache.get(fn.__name__)
        if entry:
            r = dict(entry["data"])
            r["status"] = "stale"
            r["detail"] = f"stale {fmt_countdown(now - entry['ts'])}"
            return r
        name = fn.__name__.replace("fetch_", "").title()
        return {"name": name, "windows": [], "status": "error", "detail": str(e)[:120]}

# ---------- rendering ----------

def render(providers, now, forecasts=None, switch_hint=None, advisor=None):
    lines = []
    wp = worst_pct(providers)
    icon = menu_icon_base64()
    icon_param = f" templateImage={icon}" if icon else ""
    unsafe = any(f["state"] == "UNSAFE"
                 for fs in (forecasts or {}).values() for f in fs)
    if wp is None:
        lines.append(f"— |{icon_param} color=gray")
    elif unsafe:
        lines.append(f"{round(wp)}% ! |{icon_param} color=red")
    else:
        lines.append(f"{round(wp)}% |{icon_param} color={color_for(wp)}")
    lines.append("---")
    for p in providers:
        if p["status"] in ("ok", "stale"):
            suffix = f"  ({p['detail']})" if p["status"] == "stale" else ""
            picon = provider_icon(p["name"])
            img = f" image={picon}" if picon else ""
            lines.append(f"{p['name']}{suffix} | size=13{img}")
            pf = {f["label"]: f for f in (forecasts or {}).get(p["name"], [])}
            for w in p["windows"]:
                left = f"resets in {fmt_countdown(w['resets_at'] - now)}" if w.get("resets_at") else ""
                pct = w["used_pct"]
                lines.append(
                    f"-- {w['label']:<5} {bar(pct)} {round(pct)}%  {left} | "
                    f"font=Menlo color={color_for(pct)}")
                f = pf.get(w["label"])
                if f:
                    tone = "red" if f["state"] == "UNSAFE" else "gray"
                    lines.append(f"-- {coach_line(f)} | size=11 color={tone}")
            if p.get("detail") and p["status"] == "ok":
                lines.append(f"-- {p['detail']} | color=gray size=11")
        else:
            picon = provider_icon(p["name"])
            img = f" image={picon}" if picon else ""
            lines.append(f"{p['name']} — {p['detail']} | color=gray size=12{img}")
    extras = []
    if switch_hint:
        extras.append(f"{switch_hint} | color=#8ec5ff size=12")
    if advisor and advisor.get("recommend"):
        extras.append(f"{advisor['recommend']} | color=#8ec5ff size=12")
    if advisor and advisor.get("readiness_line"):
        extras.append(f"{advisor['readiness_line']} | color=gray size=12")
    if extras:
        lines.append("---")
        lines.extend(extras)
    lines.append("---")
    panel = Path(__file__).resolve().parent / "llm_panel.py"
    lines.append(f"Open panel | bash={panel_python()} param1={panel} terminal=false")
    lines.append("Refresh now | refresh=true")
    lines.append("Open dashboards")
    for name, url in DASHBOARDS:
        lines.append(f"-- {name} | href={url}")
    return "\n".join(lines)

# ---------- providers (added in later tasks) ----------

CODEX_SESSIONS = Path.home() / ".codex" / "sessions"


def _window_label(minutes):
    if minutes == 10080:
        return "week"
    if minutes == 300:
        return "5h"
    return f"{minutes // 60}h" if minutes >= 60 else f"{minutes}m"


def parse_codex_rate_limits(lines):
    for line in reversed(lines):
        try:
            d = json.loads(line)
            rl = d["payload"]["rate_limits"]
        except Exception:
            continue
        windows = []
        for key in ("primary", "secondary"):
            w = rl.get(key)
            if w and w.get("used_percent") is not None:
                windows.append({"label": _window_label(w.get("window_minutes", 0)),
                                "used_pct": float(w["used_percent"]),
                                "resets_at": w.get("resets_at")})
        if windows:
            return windows, d.get("timestamp", "")
    return None


def fetch_codex(cache):
    if not CODEX_SESSIONS.is_dir():
        return {"name": "Codex", "windows": [], "status": "not_connected",
                "detail": "codex CLI not found"}
    files = sorted(CODEX_SESSIONS.glob("*/*/*/rollout-*.jsonl"),
                   key=lambda p: p.stat().st_mtime, reverse=True)[:5]
    for f in files:
        parsed = parse_codex_rate_limits(f.read_text(errors="replace").splitlines())
        if parsed:
            windows, ts = parsed
            age = time.time() - iso_to_epoch(ts) if ts else 0
            detail = f"as of {fmt_countdown(age)} ago" if age > 3600 else ""
            return {"name": "Codex", "windows": windows, "status": "ok", "detail": detail}
    raise RuntimeError("no rate-limit snapshot in recent sessions")


CLAUDE_WINDOWS = [("five_hour", "5h"), ("seven_day", "week"), ("seven_day_opus", "opus")]


def map_claude_usage(d):
    windows = []
    for key, label in CLAUDE_WINDOWS:
        w = d.get(key)
        if isinstance(w, dict) and w.get("utilization") is not None:
            windows.append({"label": label, "used_pct": float(w["utilization"]),
                            "resets_at": iso_to_epoch(w["resets_at"]) if w.get("resets_at") else None})
    if not windows:
        raise RuntimeError("usage response format changed")
    return windows


def _claude_creds():
    try:
        out = subprocess.run(["security", "find-generic-password",
                              "-s", "Claude Code-credentials", "-w"],
                             capture_output=True, text=True, timeout=5)
        src = out.stdout if out.returncode == 0 else None
    except subprocess.TimeoutExpired:
        src = None
    if not src:
        try:
            src = (Path.home() / ".claude" / ".credentials.json").read_text()
        except OSError:
            return None
    try:
        return json.loads(src)["claudeAiOauth"]
    except Exception:
        return None


# No OAuth refresh here: Anthropic rotates refresh tokens, and consuming the CLI's would log it out. Stale cache covers expiry gaps.
def _claude_token(cache):
    creds = _claude_creds()
    if not creds:
        raise RuntimeError("re-login: open Claude Code")
    if creds.get("expiresAt", 0) / 1000 > time.time() + 60:
        return creds["accessToken"]
    raise RuntimeError("re-login: open Claude Code")


def fetch_claude(cache):
    tok = _claude_token(cache)
    d = http_json("https://api.anthropic.com/api/oauth/usage",
                  {"Authorization": f"Bearer {tok}",
                   "anthropic-beta": "oauth-2025-04-20"})
    return {"name": "Claude", "windows": map_claude_usage(d), "status": "ok", "detail": ""}


GROK_LOG = Path.home() / ".grok" / "logs" / "unified.jsonl"


def parse_grok_billing(lines):
    """Newest 'billing: fetched credits config' log line -> (windows, iso_ts) | None."""
    for line in reversed(lines):
        if "billing: fetched credits config" not in line:
            continue
        try:
            d = json.loads(line)
            cfg = d["ctx"]["config"]
            pct = float(cfg["creditUsagePercent"])
        except Exception:
            continue
        period = cfg.get("currentPeriod") or {}
        label = "week" if "WEEKLY" in str(period.get("type", "")) else "quota"
        end = period.get("end")
        return ([{"label": label, "used_pct": pct,
                  "resets_at": iso_to_epoch(end) if end else None}],
                d.get("ts", ""))
    return None


def fetch_grok(cache):
    # Quota comes from the CLI's own local log (like Codex) — xAI's API exposes none.
    if not GROK_LOG.exists():
        return {"name": "Grok", "windows": [], "status": "not_connected",
                "detail": "grok CLI not found"}
    with open(GROK_LOG, "rb") as f:
        f.seek(max(0, GROK_LOG.stat().st_size - 1_000_000))
        lines = f.read().decode(errors="replace").splitlines()
    parsed = parse_grok_billing(lines)
    if not parsed:
        raise RuntimeError("no billing info in grok logs (run grok once)")
    windows, ts = parsed
    age = time.time() - iso_to_epoch(ts) if ts else 0
    detail = f"as of {fmt_countdown(age)} ago" if age > 3600 else ""
    return {"name": "Grok", "windows": windows, "status": "ok", "detail": detail}


GEMINI_TMP = Path.home() / ".gemini" / "tmp"
GEMINI_DAILY_CAP = 1000  # requests/day; adjust to your plan


def count_gemini_today(log_dicts, today):
    return sum(1 for entries in log_dicts for e in entries
               if isinstance(e, dict) and e.get("type") == "user"
               and str(e.get("timestamp", ""))[:10] == today)


def fetch_gemini(cache):
    if not GEMINI_TMP.is_dir():
        return {"name": "Gemini", "windows": [], "status": "not_connected",
                "detail": "gemini CLI not found"}
    logs = []
    for f in GEMINI_TMP.glob("*/logs.json"):
        try:
            logs.append(json.loads(f.read_text()))
        except Exception:
            continue
    today = datetime.now().astimezone().strftime("%Y-%m-%d")
    n = count_gemini_today(logs, today)
    midnight = (datetime.now().astimezone() + timedelta(days=1)).replace(hour=0, minute=0, second=0, microsecond=0)
    return {"name": "Gemini", "status": "ok",
            "detail": f"~{n}/{GEMINI_DAILY_CAP} reqs today (approx)",
            "windows": [{"label": "~day", "used_pct": min(100.0, n / GEMINI_DAILY_CAP * 100),
                         "resets_at": midnight.timestamp()}]}


PROVIDERS = [fetch_claude, fetch_codex, fetch_grok, fetch_gemini]


def main():
    now = time.time()
    cache = load_cache()
    providers = [run_provider(fn, cache, now) for fn in PROVIDERS]
    providers.append({"name": "Cursor", "windows": [], "status": "not_connected",
                      "detail": "no CLI found"})
    append_history(providers, now)
    maybe_prune_history(cache, now)

    forecasts = build_forecasts(providers, cache, now)
    switch_hint = pick_switch_hint(forecasts)
    for name, fs in forecasts.items():
        for f in fs:
            fire_unsafe, fire_90 = update_coach_state(cache, name, f)
            if fire_unsafe or fire_90:
                body = f"{name} {f['label']} at {round(f['used_pct'])}%"
                if f.get("lead_time"):
                    body += f" — empty {fmt_countdown(f['lead_time'])} before reset"
                if switch_hint:
                    body += f". {switch_hint}"
                notify("LLM Usage", body)
    prune_coach(cache, now)
    cache["forecast"] = forecasts
    cache["switch_hint"] = switch_hint

    advisor = None
    try:
        periods = cache.setdefault("periods", {})
        for p in providers:
            for w in p.get("windows", []):
                llm_advisor.update_periods(periods, p["name"], w)
        advisor = llm_advisor.build_advisor(providers, forecasts, load_history(),
                                            periods, llm_advisor.load_plans(), now)
        cache["advisor"] = advisor
        best = advisor["ranked"][0]["name"] if advisor["ranked"] else None
        prev = cache.get("advisor_best")
        day = datetime.now().astimezone().strftime("%Y-%m-%d")
        prev_feature = advisor["readiness"].get(prev, {}).get("feature")
        if (best and prev and best != prev and prev_feature is False
                and cache.get("advisor_notified_day") != day):
            notify("LLM Usage",
                   f"Switch to {best} — {prev} no longer has capacity for a feature")
            cache["advisor_notified_day"] = day
        cache["advisor_best"] = best
    except Exception:
        pass  # the advisor is additive: never break the coach output

    save_cache(cache)
    if "--json" in sys.argv:
        print(json.dumps(providers, indent=2))
    else:
        print(render(providers, now, forecasts, switch_hint, advisor))


if __name__ == "__main__":
    try:
        main()
    except Exception as e:  # SwiftBar must always get valid output
        print("AI err | color=red")
        print("---")
        print(str(e)[:200])
