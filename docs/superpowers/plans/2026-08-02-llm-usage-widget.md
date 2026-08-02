# LLM Usage Menu Bar Widget Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A SwiftBar plugin showing usage-limit percentages (with reset countdowns) for Claude Code, Codex, Grok, and Gemini CLI in the macOS menu bar.

**Architecture:** One stdlib-only Python script (`llm_usage.5m.py`) that SwiftBar re-runs every 5 minutes. Each provider is one fetch function returning a common dict shape; a JSON cache under `~/.cache/llm-usage/` provides stale-but-labeled fallback. Pure logic (formatting, thresholds, parsing) is unit-tested with canned data; live endpoints are verified manually per task.

**Tech Stack:** Python 3 (macOS system python3, ≥3.9), stdlib only (`urllib`, `json`, `subprocess`, `datetime`, `pathlib`). SwiftBar as menu bar host. `pytest` optional — tests are plain `assert` functions runnable via `python3 test_llm_usage.py`.

## Global Constraints

- Stdlib only; no pip installs; must run on macOS system `python3` (3.9+). Do not use `datetime.fromisoformat` on strings containing `Z` (3.11+ only) — always `.replace("Z", "+00:00")` first.
- Never print, log, or cache raw tokens in script *output*; never write back to other apps' credential stores (Keychain, `~/.codex/auth.json`, `~/.grok/auth.json`). Refreshed tokens go only in our own cache file (chmod 600).
- Every provider fetch is wrapped and time-boxed (8 s socket timeout); the script must always emit valid SwiftBar output (top-level try/except → `⚡ err`).
- Spec: `docs/superpowers/specs/2026-08-02-llm-usage-widget-design.md`. Thresholds: green < 60, orange 60–85, red > 85.
- Commit after each task with plain messages, identity `bbastia <biswajitbastia2@gmail.com>`, no AI attribution trailers.
- Empirically verified formats (recon 2026-08-02): Codex log schema VERIFIED on this machine; Claude endpoint exists (401 with expired token = auth-gated, alive); Grok endpoint UNVERIFIED (Task 4 verifies live); Gemini logs.json layout observed.

**Grok Build delegation:** The user authorized delegating to Grok Build (grok-delegate skill). Tasks 2 and 5 are bounded, self-contained grunt work suitable for delegation; Tasks 1, 3, 4, 6 stay inline (core design, credential handling, live verification). If delegation fails (e.g. `grok login` needed), do the task inline instead.

---

### Task 1: Core script — shape, helpers, cache, renderer

**Files:**
- Create: `llm_usage.5m.py`
- Create: `test_llm_usage.py`

**Interfaces:**
- Produces (used by every later task):
  - Provider result shape: `{"name": str, "windows": [{"label": str, "used_pct": float, "resets_at": int_epoch_or_None}], "status": "ok"|"stale"|"not_connected"|"error", "detail": str}` — `windows` may be empty when status ≠ ok.
  - `fmt_countdown(seconds: float) -> str` — `"2d 4h"` / `"3h 12m"` / `"12m"`.
  - `color_for(pct: float) -> str` — `"green"` / `"orange"` / `"red"`.
  - `bar(pct: float) -> str` — 8-char `▓░` bar.
  - `worst_pct(providers: list[dict]) -> float | None` — max `used_pct` over `ok`/`stale` providers.
  - `render(providers: list[dict], now: float) -> str` — full SwiftBar output.
  - `load_cache() -> dict`, `save_cache(cache: dict) -> None` — JSON at `~/.cache/llm-usage/state.json`, file mode 600.
  - `run_provider(fn, cache: dict, now: float) -> dict` — calls `fn(cache)`, on success stores `cache[fn.__name__] = {"data": result, "ts": now}`; on exception returns cached data as `status="stale"` with age in `detail`, or an `error` result.
  - `http_json(url: str, headers: dict, data: bytes|None = None, method: str|None = None) -> dict` — urllib GET/POST returning parsed JSON, 8 s timeout.

- [ ] **Step 1: Write the failing tests**

```python
#!/usr/bin/env python3
"""Assert-based tests for llm_usage pure logic. Run: python3 test_llm_usage.py"""
import importlib.util, json, time
from pathlib import Path

spec = importlib.util.spec_from_file_location("llm_usage", Path(__file__).parent / "llm_usage.5m.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


def test_fmt_countdown():
    assert m.fmt_countdown(12 * 60) == "12m"
    assert m.fmt_countdown(3 * 3600 + 12 * 60) == "3h 12m"
    assert m.fmt_countdown(2 * 86400 + 4 * 3600) == "2d 4h"
    assert m.fmt_countdown(-5) == "now"


def test_color_for():
    assert m.color_for(59.9) == "green"
    assert m.color_for(60) == "orange"
    assert m.color_for(85) == "orange"
    assert m.color_for(85.1) == "red"


def test_bar():
    assert m.bar(0) == "░" * 8
    assert m.bar(100) == "▓" * 8
    assert m.bar(50) == "▓" * 4 + "░" * 4


def test_worst_pct():
    provs = [
        {"name": "A", "status": "ok", "windows": [{"label": "5h", "used_pct": 40, "resets_at": None}]},
        {"name": "B", "status": "stale", "windows": [{"label": "wk", "used_pct": 78, "resets_at": None}]},
        {"name": "C", "status": "error", "windows": [{"label": "wk", "used_pct": 99, "resets_at": None}]},
    ]
    assert m.worst_pct(provs) == 78
    assert m.worst_pct([provs[2]]) is None


def test_render_smoke():
    now = time.time()
    provs = [
        {"name": "Codex", "status": "ok", "detail": "",
         "windows": [{"label": "week", "used_pct": 11.0, "resets_at": now + 3600}]},
        {"name": "Cursor", "status": "not_connected", "detail": "no CLI found", "windows": []},
    ]
    out = m.render(provs, now)
    assert out.splitlines()[0].startswith("⚡ 11%")
    assert "---" in out
    assert "Codex" in out and "Cursor" in out
    assert "no CLI found" in out
    assert "Refresh now" in out


def test_run_provider_stale_fallback():
    now = time.time()
    good = {"name": "X", "status": "ok", "detail": "",
            "windows": [{"label": "5h", "used_pct": 5, "resets_at": None}]}

    def fetch_x(cache):
        raise RuntimeError("boom")

    cache = {"fetch_x": {"data": good, "ts": now - 600}}
    r = m.run_provider(fetch_x, cache, now)
    assert r["status"] == "stale" and r["windows"][0]["used_pct"] == 5
    assert "10m" in r["detail"]
    r2 = m.run_provider(fetch_x, {}, now)
    assert r2["status"] == "error" and "boom" in r2["detail"]


if __name__ == "__main__":
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("all tests passed")
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `python3 test_llm_usage.py`
Expected: FAIL — `FileNotFoundError` (llm_usage.5m.py missing) or `AttributeError`.

- [ ] **Step 3: Write the core script**

```python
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
import urllib.request
from datetime import datetime, timezone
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

PROVIDERS = []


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
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `chmod +x llm_usage.5m.py && python3 test_llm_usage.py`
Expected: `all tests passed`. Also run `./llm_usage.5m.py` — expect `⚡ — | color=gray` header plus the greyed Cursor row (no providers registered yet).

- [ ] **Step 5: Commit**

```bash
git add llm_usage.5m.py test_llm_usage.py
git commit -m "Add core SwiftBar script: provider shape, cache, renderer"
```

---

### Task 2: Codex provider (local session logs) — *delegable to Grok Build*

**Files:**
- Modify: `llm_usage.5m.py` (add `fetch_codex`, register in `PROVIDERS`)
- Modify: `test_llm_usage.py` (add tests)

**Interfaces:**
- Consumes: provider shape, `iso_to_epoch` from Task 1.
- Produces: `fetch_codex(cache) -> provider dict`; pure helper `parse_codex_rate_limits(lines: list[str]) -> tuple[list[dict], str] | None` returning `(windows, iso_timestamp)` from the newest `rate_limits` line.

Verified log format (this machine, 2026-08-02): newest `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` contains lines like
`{"timestamp":"2026-08-02T07:52:22.523Z","type":"event_msg","payload":{"type":"token_count","info":{...,"rate_limits":{"primary":{"used_percent":11.0,"window_minutes":10080,"resets_at":1786260686},"secondary":null,...}}}}`

- [ ] **Step 1: Write the failing test**

```python
def test_parse_codex_rate_limits():
    line = json.dumps({
        "timestamp": "2026-08-02T07:52:22.523Z", "type": "event_msg",
        "payload": {"type": "token_count", "info": {"rate_limits": {
            "primary": {"used_percent": 11.0, "window_minutes": 10080, "resets_at": 1786260686},
            "secondary": {"used_percent": 44.5, "window_minutes": 300, "resets_at": 1786060686},
        }}}})
    windows, ts = m.parse_codex_rate_limits(["not json", "{}", line])
    assert ts == "2026-08-02T07:52:22.523Z"
    assert {"label": "week", "used_pct": 11.0, "resets_at": 1786260686} in windows
    assert {"label": "5h", "used_pct": 44.5, "resets_at": 1786060686} in windows
    assert m.parse_codex_rate_limits(["{}"]) is None
```

- [ ] **Step 2: Run test to verify it fails**

Run: `python3 test_llm_usage.py`
Expected: FAIL — `AttributeError: ... parse_codex_rate_limits`.

- [ ] **Step 3: Implement**

Add to `llm_usage.5m.py` above `PROVIDERS`, and change the registry line to `PROVIDERS = [fetch_codex]`:

```python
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
            rl = d["payload"]["info"]["rate_limits"]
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
```

- [ ] **Step 4: Run tests and live check**

Run: `python3 test_llm_usage.py && ./llm_usage.5m.py --json`
Expected: tests pass; JSON shows Codex `status: ok` with a `week` window (~11% at recon time).

- [ ] **Step 5: Commit**

```bash
git add llm_usage.5m.py test_llm_usage.py
git commit -m "Add Codex provider from local session rate-limit snapshots"
```

---

### Task 3: Claude provider (Keychain OAuth + usage endpoint)

**Files:**
- Modify: `llm_usage.5m.py` (add `fetch_claude` + helpers, register in `PROVIDERS`)
- Modify: `test_llm_usage.py` (add tests)

**Interfaces:**
- Consumes: `http_json`, `iso_to_epoch`, provider shape from Task 1.
- Produces: `fetch_claude(cache) -> provider dict`; pure helper `map_claude_usage(d: dict) -> list[dict]` (endpoint response → windows).

Auth chain: ① our cached refreshed token (`cache["_claude_tok"] = {"tok": str, "exp": epoch}`) if unexpired → ② Keychain item `Claude Code-credentials` (JSON, `claudeAiOauth.{accessToken,refreshToken,expiresAt}` — `expiresAt` in **milliseconds**) → ③ `~/.claude/.credentials.json` same shape. If the best token is expired, refresh via `POST https://console.anthropic.com/v1/oauth/token` with JSON body `{"grant_type": "refresh_token", "refresh_token": <rt>, "client_id": "9d1c250a-e61b-44d9-88ed-5944d1962f5e"}` (Claude Code's public OAuth client id); store the new access token ONLY in our cache — never write Keychain. Any auth failure → status `error`, detail `re-login: open Claude Code`.

Usage: `GET https://api.anthropic.com/api/oauth/usage`, headers `Authorization: Bearer <tok>`, `anthropic-beta: oauth-2025-04-20`. Response has per-window objects (`five_hour`, `seven_day`, possibly `seven_day_opus`/others) each with `utilization` (0–100) and `resets_at` (ISO). Endpoint alive as of 2026-08-02 (401 with expired token). Map defensively — skip absent keys; if none of the known keys are present, raise `RuntimeError("usage response format changed")` so the stale-cache path engages.

- [ ] **Step 1: Write the failing test**

```python
def test_map_claude_usage():
    d = {"five_hour": {"utilization": 62, "resets_at": "2026-08-02T12:00:00Z"},
         "seven_day": {"utilization": 41.5, "resets_at": "2026-08-05T00:00:00+00:00"},
         "ignored": {"foo": 1}}
    ws = m.map_claude_usage(d)
    assert {"label": "5h", "used_pct": 62.0,
            "resets_at": m.iso_to_epoch("2026-08-02T12:00:00Z")} in ws
    assert any(w["label"] == "week" and w["used_pct"] == 41.5 for w in ws)
    try:
        m.map_claude_usage({"unknown": {}})
        assert False, "should raise"
    except RuntimeError:
        pass
```

- [ ] **Step 2: Run test to verify it fails**

Run: `python3 test_llm_usage.py`
Expected: FAIL — `AttributeError: ... map_claude_usage`.

- [ ] **Step 3: Implement**

Add to `llm_usage.5m.py`; extend registry to `PROVIDERS = [fetch_claude, fetch_codex]`:

```python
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
    out = subprocess.run(["security", "find-generic-password",
                          "-s", "Claude Code-credentials", "-w"],
                         capture_output=True, text=True)
    src = out.stdout if out.returncode == 0 else None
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
        r = http_json("https://console.anthropic.com/v1/oauth/token",
                      {"Content-Type": "application/json"}, data=body)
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
```

- [ ] **Step 4: Run tests and live check**

Run: `python3 test_llm_usage.py && ./llm_usage.5m.py --json`
Expected: tests pass. Live: Claude `status: ok` with `5h`/`week` windows. If the refresh grant is rejected (token store fully expired), expect `error` + `re-login: open Claude Code` — then briefly open Claude Code and re-run to confirm `ok`. If the response has different window keys, adjust `CLAUDE_WINDOWS` to the observed keys before committing.

- [ ] **Step 5: Commit**

```bash
git add llm_usage.5m.py test_llm_usage.py
git commit -m "Add Claude provider via Keychain OAuth and usage endpoint"
```

---

### Task 4: Grok provider (OIDC refresh + endpoint verification)

**Files:**
- Modify: `llm_usage.5m.py` (add `fetch_grok` + helpers, register in `PROVIDERS`)
- Modify: `test_llm_usage.py` (add tests)

**Interfaces:**
- Consumes: `http_json`, provider shape from Task 1.
- Produces: `fetch_grok(cache) -> provider dict`; pure helper `scan_quota_fields(d: dict) -> list[dict]` (recursive search for quota-ish numeric pairs → windows).

Known (recon): `~/.grok/auth.json` maps `"<issuer>::<client_id>"` → `{key: access_jwt, refresh_token, expires_at: ISO, oidc_issuer: "https://auth.x.ai", oidc_client_id, ...}`. The CLI talks to `https://cli-chat-proxy.grok.com/v1/user`. UNVERIFIED whether any endpoint exposes subscription quota — this task verifies live and degrades gracefully to `not_connected` with detail `quota not exposed by xAI` if not.

Token refresh (only when `expires_at` past): fetch `{oidc_issuer}/.well-known/openid-configuration` → `token_endpoint`; POST urlencoded `grant_type=refresh_token&refresh_token=...&client_id=...`; cache result in `cache["_grok_tok"] = {"tok", "exp"}` only — never rewrite `~/.grok/auth.json`.

- [ ] **Step 1: Write the failing test**

```python
def test_scan_quota_fields():
    d = {"user": {"plan": "supergrok",
                  "rate_limits": {"window_hours": 2, "used": 30, "limit": 100,
                                  "resets_at": 1786260686}},
         "noise": [1, 2]}
    ws = m.scan_quota_fields(d)
    assert ws == [{"label": "2h", "used_pct": 30.0, "resets_at": 1786260686}]
    assert m.scan_quota_fields({"nothing": {"here": True}}) == []
    d2 = {"limits": {"remaining_percent": 40}}
    assert m.scan_quota_fields(d2) == [{"label": "quota", "used_pct": 60.0, "resets_at": None}]
```

- [ ] **Step 2: Run test to verify it fails**

Run: `python3 test_llm_usage.py`
Expected: FAIL — `AttributeError: ... scan_quota_fields`.

- [ ] **Step 3: Implement**

Add to `llm_usage.5m.py`; extend registry to `PROVIDERS = [fetch_claude, fetch_codex, fetch_grok]`:

```python
import urllib.parse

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
```

- [ ] **Step 4: Run tests and live verification**

Run: `python3 test_llm_usage.py && ./llm_usage.5m.py --json`
Expected: tests pass. Live outcomes, in order of likelihood: (a) Grok `ok` with real windows — done; (b) `not_connected` / `quota not exposed by xAII` — inspect the actual `/v1/user` response keys with a one-off `python3 -c` dump (redact values), and if quota lives under different field names, extend `scan_quota_fields` patterns and re-run; (c) `re-login: grok login` — run `grok login` (user action) and re-verify. If after (b) no quota field exists anywhere, keep the graceful row and note it in the README (Task 6).

- [ ] **Step 5: Commit**

```bash
git add llm_usage.5m.py test_llm_usage.py
git commit -m "Add Grok provider with OIDC refresh and quota field scan"
```

---

### Task 5: Gemini provider (approximate daily request count) — *delegable to Grok Build*

**Files:**
- Modify: `llm_usage.5m.py` (add `fetch_gemini`, register in `PROVIDERS`)
- Modify: `test_llm_usage.py` (add test)

**Interfaces:**
- Consumes: provider shape from Task 1.
- Produces: `fetch_gemini(cache) -> provider dict`; pure helper `count_gemini_today(log_dicts: list, today: str) -> int`.

Gemini CLI exposes no quota API. Approximation: count today's user messages across `~/.gemini/tmp/*/logs.json` (each file is a JSON list of `{"sessionId", "messageId", "type", "message", "timestamp"}`; count `type == "user"` with `timestamp[:10] == today`) against `GEMINI_DAILY_CAP = 1000` (Gemini CLI free-tier daily request cap; constant at top of the provider — edit if on a different plan). Displayed with `~` prefix and `resets_at` = next local midnight. If no logs dir → `not_connected`.

- [ ] **Step 1: Write the failing test**

```python
def test_count_gemini_today():
    logs = [
        [{"type": "user", "timestamp": "2026-08-02T09:00:00.000Z"},
         {"type": "user", "timestamp": "2026-08-01T09:00:00.000Z"},
         {"type": "model", "timestamp": "2026-08-02T09:00:01.000Z"}],
        [{"type": "user", "timestamp": "2026-08-02T10:00:00.000Z"}],
    ]
    assert m.count_gemini_today(logs, "2026-08-02") == 2
    assert m.count_gemini_today([], "2026-08-02") == 0
```

- [ ] **Step 2: Run test to verify it fails**

Run: `python3 test_llm_usage.py`
Expected: FAIL — `AttributeError: ... count_gemini_today`.

- [ ] **Step 3: Implement**

Add to `llm_usage.5m.py`; final registry `PROVIDERS = [fetch_claude, fetch_codex, fetch_grok, fetch_gemini]`:

```python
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
    today = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    n = count_gemini_today(logs, today)
    midnight = datetime.now(timezone.utc).replace(hour=23, minute=59, second=59)
    return {"name": "Gemini", "status": "ok",
            "detail": f"~{n}/{GEMINI_DAILY_CAP} reqs today (approx)",
            "windows": [{"label": "~day", "used_pct": min(100.0, n / GEMINI_DAILY_CAP * 100),
                         "resets_at": midnight.timestamp()}]}
```

- [ ] **Step 4: Run tests and live check**

Run: `python3 test_llm_usage.py && ./llm_usage.5m.py --json`
Expected: tests pass; Gemini row `ok` with `~day` window and a plausible count.

- [ ] **Step 5: Commit**

```bash
git add llm_usage.5m.py test_llm_usage.py
git commit -m "Add approximate Gemini daily-request provider"
```

---

### Task 6: Install into SwiftBar + README

**Files:**
- Create: `README.md`
- (System) symlink into the SwiftBar plugins folder

**Interfaces:**
- Consumes: the finished script from Tasks 1–5.

- [ ] **Step 1: Ensure SwiftBar is installed and get its plugin folder**

```bash
brew list --cask swiftbar >/dev/null 2>&1 || brew install --cask swiftbar
open -a SwiftBar
defaults read com.ameba.SwiftBar PluginDirectory 2>/dev/null || echo "~/Documents/SwiftBar (choose on first launch)"
```

If SwiftBar asks for a plugin folder on first launch, pick one (e.g. `~/Documents/SwiftBar`) and re-read the default.

- [ ] **Step 2: Symlink the plugin**

```bash
PLUGDIR=$(defaults read com.ameba.SwiftBar PluginDirectory)
ln -sf "$(pwd)/llm_usage.5m.py" "$PLUGDIR/llm_usage.5m.py"
```

- [ ] **Step 3: Verify in the menu bar**

Expected: `⚡ NN%` appears in the menu bar within seconds; dropdown shows Claude/Codex/Grok/Gemini rows with bars and reset countdowns, greyed Cursor row, Refresh now, dashboards submenu. Colors match thresholds. If not, run `./llm_usage.5m.py` in a terminal and fix what it prints.

- [ ] **Step 4: Write README.md**

```markdown
# LLM Usage — menu bar widget

SwiftBar plugin showing usage-limit percentages and reset countdowns for
Claude Code, Codex, Grok, and Gemini CLI. Reads each CLI's existing local
credentials/logs — no keys to paste, nothing leaves your machine except the
providers' own usage endpoints.

## Install
1. `brew install --cask swiftbar` and pick a plugin folder on first launch.
2. `ln -sf "$(pwd)/llm_usage.5m.py" "<plugin folder>/llm_usage.5m.py"`

Refreshes every 5 min (rename `5m` in the filename to change).

## Rows
- **Claude** — 5h / week windows from the account's usage endpoint.
- **Codex** — 5h / week from the CLI's local rate-limit snapshots
  ("as of X ago" = time of your last Codex session).
- **Grok** — shown only if xAI exposes quota; otherwise greyed.
- **Gemini** — approximate: today's request count from local logs vs
  `GEMINI_DAILY_CAP` in the script.
- **Cursor** — not connected (no supported local source yet).

"re-login: …" rows mean that CLI's token expired — open/log into that CLI.

## Dev
- `./llm_usage.5m.py` — prints menu text; `--json` for raw data.
- `python3 test_llm_usage.py` — offline unit tests.
```

- [ ] **Step 5: Run full test suite and commit**

```bash
python3 test_llm_usage.py
git add README.md
git commit -m "Add README and SwiftBar install instructions"
```

---

## Self-Review Notes

- **Spec coverage:** menu bar worst-% (T1 render), per-provider bars + countdowns (T1), stale cache (T1 run_provider), Claude (T3), Codex (T2), Grok (T4), Gemini approx (T5), Cursor greyed row (T1 main), re-login messages (T3/T4), always-valid output (T1 main), dashboards + refresh (T1 render), install (T6). Out-of-scope items from spec remain out.
- **Type consistency:** all providers return the Task 1 shape; `resets_at` is epoch seconds or `None` everywhere (ISO converted at the provider boundary).
- **Known risk:** Task 3/4 live endpoints may differ from recon — both tasks contain explicit live-verification steps with fallback behavior, so the plan cannot dead-end.
