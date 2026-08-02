#!/usr/bin/env python3
# <bitbar.title>LLM Usage</bitbar.title>
# <swiftbar.hideRunInTerminal>true</swiftbar.hideRunInTerminal>
"""SwiftBar plugin: usage-limit percentages for LLM subscriptions.
Standalone: ./llm_usage.5m.py  |  machine-readable: ./llm_usage.5m.py --json
"""
import json
import os
import subprocess
import sys
import time
import urllib.parse
import urllib.request
from datetime import datetime, timezone, timedelta
from pathlib import Path

CACHE_DIR = Path.home() / ".cache" / "llm-usage"
CACHE_FILE = CACHE_DIR / "state.json"
TIMEOUT = 8
DASHBOARDS = [
    ("Claude", "https://claude.ai/settings/usage"),
    ("Codex", "https://chatgpt.com/codex/settings/usage"),
    ("Grok", "https://grok.com"),
    ("Gemini", "https://aistudio.google.com"),
]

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

# ---------- cache ----------

def load_cache():
    try:
        return json.loads(CACHE_FILE.read_text())
    except Exception:
        return {}


def save_cache(cache):
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    CACHE_FILE.write_text(json.dumps(cache))
    os.chmod(CACHE_FILE, 0o600)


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

def render(providers, now):
    lines = []
    wp = worst_pct(providers)
    if wp is None:
        lines.append("⚡ — | color=gray")
    else:
        lines.append(f"⚡ {round(wp)}% | color={color_for(wp)}")
    lines.append("---")
    for p in providers:
        if p["status"] in ("ok", "stale"):
            suffix = f"  ({p['detail']})" if p["status"] == "stale" else ""
            lines.append(f"{p['name']}{suffix} | size=13")
            for w in p["windows"]:
                left = f"resets in {fmt_countdown(w['resets_at'] - now)}" if w.get("resets_at") else ""
                pct = w["used_pct"]
                lines.append(
                    f"-- {w['label']:<5} {bar(pct)} {round(pct)}%  {left} | "
                    f"font=Menlo color={color_for(pct)}")
            if p.get("detail") and p["status"] == "ok":
                lines.append(f"-- {p['detail']} | color=gray size=11")
        else:
            lines.append(f"{p['name']} — {p['detail']} | color=gray size=12")
    lines.append("---")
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
    return {"name": "Codex", "windows": [], "status": "error",
            "detail": "no rate-limit snapshot in recent sessions"}


CLAUDE_CLIENT_ID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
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


def _claude_token(cache):
    tok = cache.get("_claude_tok")
    if tok and tok["exp"] > time.time() + 60:
        return tok["tok"]
    creds = _claude_creds()
    if not creds:
        raise RuntimeError("re-login: open Claude Code")
    if creds.get("expiresAt", 0) / 1000 > time.time() + 60:
        return creds["accessToken"]
    body = json.dumps({"grant_type": "refresh_token",
                       "refresh_token": creds.get("refreshToken", ""),
                       "client_id": CLAUDE_CLIENT_ID}).encode()
    try:
        r = http_json("https://platform.claude.com/v1/oauth/token",
                      {"Content-Type": "application/json",
                       "User-Agent": "claude-cli/2.0 (external, cli)"}, data=body)
        cache["_claude_tok"] = {"tok": r["access_token"],
                                "exp": time.time() + r.get("expires_in", 3600)}
        return r["access_token"]
    except Exception:
        raise RuntimeError("re-login: open Claude Code")


def fetch_claude(cache):
    tok = _claude_token(cache)
    d = http_json("https://api.anthropic.com/api/oauth/usage",
                  {"Authorization": f"Bearer {tok}",
                   "anthropic-beta": "oauth-2025-04-20"})
    return {"name": "Claude", "windows": map_claude_usage(d), "status": "ok", "detail": ""}


GROK_AUTH = Path.home() / ".grok" / "auth.json"
GROK_API = "https://cli-chat-proxy.grok.com"


def scan_quota_fields(d):
    """Best-effort: find used/limit or remaining_percent pairs anywhere in d."""
    found = []

    def walk(node):
        if isinstance(node, dict):
            if node.get("used") is not None and node.get("limit"):
                hours = node.get("window_hours")
                found.append({"label": f"{hours}h" if hours else "quota",
                              "used_pct": float(node["used"]) / float(node["limit"]) * 100,
                              "resets_at": node.get("resets_at")})
                return
            if node.get("remaining_percent") is not None:
                found.append({"label": "quota",
                              "used_pct": 100.0 - float(node["remaining_percent"]),
                              "resets_at": node.get("resets_at")})
                return
            for v in node.values():
                walk(v)
        elif isinstance(node, list):
            for v in node:
                walk(v)

    walk(d)
    return found


def _grok_token(cache):
    tok = cache.get("_grok_tok")
    if tok and tok["exp"] > time.time() + 60:
        return tok["tok"]
    entry = next(iter(json.loads(GROK_AUTH.read_text()).values()))
    if iso_to_epoch(entry["expires_at"]) > time.time() + 60:
        return entry["key"]
    wk = http_json(entry["oidc_issuer"] + "/.well-known/openid-configuration", {})
    body = urllib.parse.urlencode({"grant_type": "refresh_token",
                                   "refresh_token": entry["refresh_token"],
                                   "client_id": entry["oidc_client_id"]}).encode()
    r = http_json(wk["token_endpoint"],
                  {"Content-Type": "application/x-www-form-urlencoded"}, data=body)
    cache["_grok_tok"] = {"tok": r["access_token"],
                          "exp": time.time() + r.get("expires_in", 3600)}
    return r["access_token"]


def fetch_grok(cache):
    if not GROK_AUTH.exists():
        return {"name": "Grok", "windows": [], "status": "not_connected",
                "detail": "grok CLI not logged in"}
    try:
        tok = _grok_token(cache)
    except Exception:
        raise RuntimeError("re-login: grok login")
    d = http_json(GROK_API + "/v1/user", {"Authorization": f"Bearer {tok}"})
    windows = scan_quota_fields(d)
    if not windows:
        return {"name": "Grok", "windows": [], "status": "not_connected",
                "detail": "quota not exposed by xAI"}
    return {"name": "Grok", "windows": windows, "status": "ok", "detail": ""}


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
    save_cache(cache)
    if "--json" in sys.argv:
        print(json.dumps(providers, indent=2))
    else:
        print(render(providers, now))


if __name__ == "__main__":
    try:
        main()
    except Exception as e:  # SwiftBar must always get valid output
        print("⚡ err | color=red")
        print("---")
        print(str(e)[:200])
