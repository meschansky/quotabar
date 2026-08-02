# Capacity & Subscription Advisor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Tell the user which provider to use for the work they are about to do, whether they have capacity to finish it, and — over months — whether each subscription is worth keeping.

**Architecture:** All new logic lives in a new stdlib-only module `llm_advisor.py` as pure functions. `llm_usage.5m.py` imports it, computes an advisor block each tick, and stores it in `state.json`; `llm_panel.py` reads and renders. Both entry points prepend their resolved directory to `sys.path` so the import works through SwiftBar's symlink.

**Tech Stack:** Python stdlib only (`json`, `statistics`, `pathlib`, `time`). Assert-style tests run via `python3 test_llm_advisor.py`.

## Global Constraints

- Stdlib only; no pip installs; Python 3.9+ (`/usr/bin/python3` must run the panel path). No `datetime.fromisoformat` on `Z` strings without `.replace("Z", "+00:00")`.
- Every advisor function is **pure and total**: empty lists, zero rates, missing `resets_at`, absent history all return `None` / "learning" — never raise.
- No network calls, no writes outside `~/.cache/llm-usage/state.json`, no writes to any CLI config. The panel remains read-only.
- Never invent prices. Prices come only from `~/.config/llm-usage/plans.json`; absent price → utilization-only output.
- The widget must always emit valid SwiftBar output: the advisor block is wrapped so a failure degrades to existing coach output.
- Commit identity `bbastia <biswajitbastia2@gmail.com>`, plain messages, no AI attribution trailers.
- Spec: `docs/superpowers/specs/2026-08-03-capacity-advisor-design.md`.

**Delegation:** every task below is handed to Grok Build with the task text as its brief. The controller verifies live, reviews, and commits.

---

### Task 1: Learning core — rates, sessions, task sizes

**Files:**
- Create: `llm_advisor.py`
- Create: `test_llm_advisor.py`

**Interfaces:**
- Produces:
  - `percentile(values: list[float], p: float) -> float | None`
  - `active_intervals(samples: list[dict]) -> list[tuple[float, float, float]]` — `(end_ts, hours, rate)` for consecutive same-period samples where `used_pct` rose.
  - `typical_rate(samples: list[dict]) -> float | None` — median rate of active intervals, `None` under `MIN_INTERVALS`.
  - `sessions(samples: list[dict]) -> list[float]` — session durations in hours.
  - `task_sizes(all_samples: list[list[dict]]) -> dict[str, float] | None` — `{"quick fix", "feature", "long run"}` in hours.
  - Constants `ACTIVE_RATE`, `MIN_INTERVALS`, `SESSION_GAP`, `MIN_SESSIONS`, `TASK_PERCENTILES`.

- [ ] **Step 1: Write the failing tests**

```python
#!/usr/bin/env python3
"""Assert-based tests for llm_advisor. Run: python3 test_llm_advisor.py"""
import importlib.util
import json
import tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("llm_advisor", Path(__file__).parent / "llm_advisor.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

HOUR = 3600.0


def S(pairs, resets_at=1_000_000.0):
    """pairs = [(ts, used_pct)] or [(ts, used_pct, resets_at)]"""
    out = []
    for p in pairs:
        out.append({"ts": p[0], "used_pct": p[1],
                    "resets_at": p[2] if len(p) > 2 else resets_at})
    return out


def test_percentile():
    assert m.percentile([], 50) is None
    assert m.percentile([5.0], 50) == 5.0
    assert m.percentile([1.0, 2.0, 3.0, 4.0], 50) == 2.5
    assert m.percentile([1.0, 2.0, 3.0, 4.0], 25) == 1.75
    assert m.percentile([1.0, 2.0, 3.0, 4.0], 100) == 4.0


def test_active_intervals_only_counts_rising_usage():
    s = S([(0, 10.0), (HOUR, 20.0), (2 * HOUR, 20.0), (3 * HOUR, 19.0), (4 * HOUR, 25.0)])
    got = m.active_intervals(s)
    assert [round(r, 2) for _, _, r in got] == [10.0, 6.0]
    assert got[0][0] == HOUR and abs(got[0][1] - 1.0) < 1e-9


def test_active_intervals_ignores_cross_period_pairs():
    # a reset (>5pt drop) between two samples must not become a negative interval
    s = S([(0, 90.0), (HOUR, 4.0), (2 * HOUR, 14.0)])
    got = m.active_intervals(s)
    assert [round(r, 2) for _, _, r in got] == [10.0]


def test_typical_rate():
    assert m.typical_rate([]) is None
    rising = S([(i * HOUR, i * 5.0) for i in range(4)])
    assert m.typical_rate(rising) is None            # only 3 intervals < MIN_INTERVALS
    many = S([(i * HOUR, i * 5.0) for i in range(12)])
    assert abs(m.typical_rate(many) - 5.0) < 1e-9
    idle = S([(i * HOUR, 42.0) for i in range(12)])
    assert m.typical_rate(idle) is None              # no active intervals at all


def test_sessions_split_on_gaps():
    # two bursts of work separated by a 2h gap
    pairs = [(0, 0.0), (600, 5.0), (1200, 10.0)]
    pairs += [(1200 + 2 * HOUR + i * 600, 10.0 + i * 5.0) for i in range(1, 4)]
    durs = m.sessions(S(pairs))
    assert len(durs) == 2
    assert abs(durs[0] - (1200 / HOUR)) < 1e-9
    assert abs(durs[1] - (1800 / HOUR)) < 1e-9


def test_task_sizes_needs_enough_sessions():
    one = [S([(0, 0.0), (HOUR, 10.0)])]
    assert m.task_sizes(one) is None
    windows = []
    for k in range(6):
        base = k * 10 * HOUR
        span = (k + 1) * HOUR
        windows.append(S([(base, 0.0), (base + span, 10.0 * (k + 1))]))
    sizes = m.task_sizes(windows)
    assert set(sizes) == {"quick fix", "feature", "long run"}
    assert sizes["quick fix"] < sizes["feature"] < sizes["long run"]


if __name__ == "__main__":
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("all tests passed")
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `python3 test_llm_advisor.py`
Expected: FAIL — `llm_advisor.py` does not exist.

- [ ] **Step 3: Implement**

```python
#!/usr/bin/env python3
"""Capacity & subscription advisor for the LLM usage widget.

Pure functions only: given usage history and forecasts, work out how much
working time each provider still has, which one to use, and whether each
subscription earns its price. Computed by the widget, rendered by the panel.
"""
import json
import statistics
from pathlib import Path

ACTIVE_RATE = 0.5          # %/h — below this the user was idle, not working
MIN_INTERVALS = 8          # active intervals needed before a rate is trusted
SESSION_GAP = 30 * 60      # a longer quiet gap starts a new session
MIN_SESSIONS = 5           # sessions needed before task sizes are trusted
TASK_PERCENTILES = {"quick fix": 25, "feature": 50, "long run": 90}
RESET_DROP = 5.0           # a bigger drop than this means the period reset


def percentile(values, p):
    """Linear-interpolated percentile of an unsorted list; None when empty."""
    vals = sorted(v for v in values if v is not None)
    if not vals:
        return None
    if len(vals) == 1:
        return vals[0]
    k = (len(vals) - 1) * (p / 100.0)
    lo = int(k)
    hi = min(lo + 1, len(vals) - 1)
    return vals[lo] + (vals[hi] - vals[lo]) * (k - lo)


def active_intervals(samples):
    """(end_ts, hours, rate) for consecutive samples where usage rose."""
    rows = sorted(samples, key=lambda s: s["ts"])
    out = []
    for prev, cur in zip(rows, rows[1:]):
        delta = cur["used_pct"] - prev["used_pct"]
        hours = (cur["ts"] - prev["ts"]) / 3600.0
        if hours <= 0 or delta <= 0 or delta < -RESET_DROP:
            continue
        rate = delta / hours
        if rate >= ACTIVE_RATE:
            out.append((cur["ts"], hours, rate))
    return out


def typical_rate(samples):
    """Median %/h while actually working, or None when not yet knowable."""
    rates = [r for _, _, r in active_intervals(samples)]
    if len(rates) < MIN_INTERVALS:
        return None
    return statistics.median(rates)


def sessions(samples):
    """Durations (hours) of work sessions; a >SESSION_GAP quiet gap splits them."""
    ivs = active_intervals(samples)
    if not ivs:
        return []
    durations, start, last = [], ivs[0][0] - ivs[0][1] * 3600.0, ivs[0][0]
    for end_ts, hours, _ in ivs[1:]:
        if end_ts - hours * 3600.0 - last > SESSION_GAP:
            durations.append((last - start) / 3600.0)
            start = end_ts - hours * 3600.0
        last = end_ts
    durations.append((last - start) / 3600.0)
    return [d for d in durations if d > 0]


def task_sizes(all_samples):
    """{"quick fix"|"feature"|"long run": hours} learned from session lengths."""
    durations = []
    for samples in all_samples:
        durations.extend(sessions(samples))
    if len(durations) < MIN_SESSIONS:
        return None
    return {name: percentile(durations, p) for name, p in TASK_PERCENTILES.items()}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `python3 test_llm_advisor.py`
Expected: `all tests passed` (6 tests).

- [ ] **Step 5: Commit**

```bash
git add llm_advisor.py test_llm_advisor.py
git commit -m "Add advisor learning core: working rates, sessions, task sizes"
```

---

### Task 2: Capacity, readiness, ranking, pace

**Files:**
- Modify: `llm_advisor.py`
- Modify: `test_llm_advisor.py`

**Interfaces:**
- Consumes: `typical_rate`, `task_sizes` from Task 1.
- Produces:
  - `capacity_hours(window: dict, rate: float | None) -> float | None`
  - `window_ready(window, rate, now, task_hours) -> bool | None`
  - `provider_capacity(windows, rates, now) -> float | None` — min across windows.
  - `provider_readiness(windows, rates, now, sizes) -> dict[str, bool | None]`
  - `rank_providers(caps: dict[str, tuple[float | None, bool]]) -> list[dict]` — sorted best-first, entries `{"name", "capacity", "approx"}`.
  - `recommend_line(ranked) -> str | None`, `readiness_line(readiness) -> str | None`
  - `pace_note(f: dict) -> str` — forecast dict → "31% over safe pace" etc.
  - `fmt_hours(h: float | None) -> str`

- [ ] **Step 1: Write the failing tests**

Append to `test_llm_advisor.py` before `if __name__ == "__main__":`

```python
def test_capacity_hours():
    w = {"label": "5h", "used_pct": 40.0, "resets_at": None}
    assert abs(m.capacity_hours(w, 10.0) - 6.0) < 1e-9
    assert m.capacity_hours(w, None) is None
    assert m.capacity_hours(w, 0.0) is None
    assert m.capacity_hours({"label": "5h", "used_pct": 100.0}, 10.0) == 0.0


def test_window_ready_both_routes():
    now = 1_000_000.0
    # route 1: plenty of quota outright (6h capacity, 2h task)
    w = {"label": "week", "used_pct": 40.0, "resets_at": now + 100 * HOUR}
    assert m.window_ready(w, 10.0, now, 2.0) is True
    assert m.window_ready(w, 10.0, now, 9.0) is False
    # route 2: only 1h of quota left, but the window resets in 30 min
    w2 = {"label": "5h", "used_pct": 90.0, "resets_at": now + 0.5 * HOUR}
    assert m.window_ready(w2, 10.0, now, 8.0) is True
    # unknown rate -> unknown readiness
    assert m.window_ready(w, None, now, 1.0) is None


def test_provider_capacity_and_readiness_take_the_tightest_window():
    now = 1_000_000.0
    windows = [{"label": "5h", "used_pct": 90.0, "resets_at": now + 100 * HOUR},
               {"label": "week", "used_pct": 20.0, "resets_at": now + 100 * HOUR}]
    rates = {"5h": 10.0, "week": 10.0}
    assert abs(m.provider_capacity(windows, rates, now) - 1.0) < 1e-9
    sizes = {"quick fix": 0.5, "feature": 2.0, "long run": 6.0}
    r = m.provider_readiness(windows, rates, now, sizes)
    assert r == {"quick fix": True, "feature": False, "long run": False}
    assert m.provider_readiness(windows, rates, now, None) == {}


def test_rank_providers_and_lines():
    ranked = m.rank_providers({"Claude": (1.0, False), "Codex": (9.0, False),
                               "Gemini": (99.0, True), "Grok": (6.0, False)})
    assert [r["name"] for r in ranked] == ["Gemini", "Codex", "Grok", "Claude"]
    assert ranked[0]["approx"] is True
    line = m.recommend_line(ranked)
    assert line.startswith("Use Gemini now") and "fallback Codex" in line
    assert "approx" in line
    assert m.recommend_line([]) is None
    assert m.rank_providers({"X": (None, False)}) == []
    assert m.readiness_line({"quick fix": True, "feature": False}) == \
        "Ready for: quick fix ✓ · feature ✗"
    assert m.readiness_line({}) is None


def test_pace_note():
    assert m.pace_note({"rate": 10.0, "safe_rate": 5.0}) == "100% over safe pace"
    assert m.pace_note({"rate": 4.0, "safe_rate": 5.0}) == "well within pace"
    assert m.pace_note({"rate": 5.0, "safe_rate": 5.0}) == "at safe pace"
    assert m.pace_note({"rate": None, "safe_rate": 5.0}) == ""
    assert m.pace_note({"rate": 5.0, "safe_rate": None}) == ""


def test_fmt_hours():
    assert m.fmt_hours(None) == "—"
    assert m.fmt_hours(0.4) == "24m"
    assert m.fmt_hours(2.0) == "2h"
    assert m.fmt_hours(2.5) == "2h 30m"
    assert m.fmt_hours(200.0) == "8d+"
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `python3 test_llm_advisor.py`
Expected: FAIL — `AttributeError: ... capacity_hours`.

- [ ] **Step 3: Implement**

Append to `llm_advisor.py`:

```python
def fmt_hours(h):
    if h is None:
        return "—"
    if h >= 192:
        return "8d+"
    mins = int(round(h * 60))
    hh, mm = divmod(mins, 60)
    if hh and mm:
        return f"{hh}h {mm}m"
    if hh:
        return f"{hh}h"
    return f"{mm}m"


def capacity_hours(window, rate):
    """Hours of typical work left in this window, or None when unknowable."""
    if not rate or rate <= 0:
        return None
    return max(0.0, 100.0 - window["used_pct"]) / rate


def window_ready(window, rate, now, task_hours):
    """True when the task fits, either on quota left or because the window refills."""
    cap = capacity_hours(window, rate)
    if cap is None:
        return None
    if cap >= task_hours:
        return True
    resets_at = window.get("resets_at")
    if resets_at and (resets_at - now) / 3600.0 <= cap:
        return True
    return False


def provider_capacity(windows, rates, now):
    """Capacity of the tightest window, or None when no window is knowable."""
    caps = [c for c in (capacity_hours(w, rates.get(w["label"])) for w in windows)
            if c is not None]
    return min(caps) if caps else None


def provider_readiness(windows, rates, now, sizes):
    """{task name: bool|None} — every window must allow the task."""
    if not sizes or not windows:
        return {}
    out = {}
    for name, hours in sizes.items():
        verdicts = [window_ready(w, rates.get(w["label"]), now, hours) for w in windows]
        if any(v is None for v in verdicts):
            out[name] = None
        else:
            out[name] = all(verdicts)
    return out


def rank_providers(caps):
    """caps = {name: (capacity_hours|None, approx)} -> best-first list of dicts."""
    rows = [{"name": n, "capacity": c, "approx": a} for n, (c, a) in caps.items()
            if c is not None]
    return sorted(rows, key=lambda r: r["capacity"], reverse=True)


def recommend_line(ranked):
    if not ranked:
        return None
    best = ranked[0]
    approx = " (approx)" if best["approx"] else ""
    line = f"Use {best['name']} now (≈{fmt_hours(best['capacity'])}){approx}"
    if len(ranked) > 1:
        line += f" · fallback {ranked[1]['name']} (≈{fmt_hours(ranked[1]['capacity'])})"
    return line


def readiness_line(readiness):
    if not readiness:
        return None
    marks = {True: "✓", False: "✗", None: "?"}
    order = [k for k in TASK_PERCENTILES if k in readiness]
    return "Ready for: " + " · ".join(f"{k} {marks[readiness[k]]}" for k in order)


def pace_note(f):
    rate, safe = f.get("rate"), f.get("safe_rate")
    if rate is None or not safe:
        return ""
    ratio = rate / safe
    if ratio > 1.1:
        return f"{round((ratio - 1) * 100)}% over safe pace"
    if ratio < 0.9:
        return "well within pace"
    return "at safe pace"
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `python3 test_llm_advisor.py`
Expected: `all tests passed` (12 tests).

- [ ] **Step 5: Commit**

```bash
git add llm_advisor.py test_llm_advisor.py
git commit -m "Add capacity, task readiness, provider ranking, and pace notes"
```

---

### Task 3: Period roll-up, plan config, subscription verdicts, build_advisor

**Files:**
- Modify: `llm_advisor.py`
- Modify: `test_llm_advisor.py`

**Interfaces:**
- Consumes: everything from Tasks 1–2.
- Produces:
  - `update_periods(periods: dict, provider: str, window: dict) -> None` — mutates.
  - `load_plans(path: Path | None = None) -> dict`
  - `verdict(peaks: list[float]) -> str` — `unknown|cancel|downgrade|keep|upgrade`.
  - `subscription_rows(periods: dict, plans: dict) -> list[dict]` with keys
    `provider,label,periods,peak,avg,verdict,monthly_cost,currency,saving`.
  - `build_advisor(providers, forecasts, history, periods, plans, now) -> dict` with keys
    `rates, sizes, ranked, readiness, recommend, readiness_line, pace, subscriptions`.
  - Constants `PLANS_FILE`, `PERIOD_CAP`, `MIN_PERIODS`, `CANCEL_PCT`, `DOWNGRADE_PCT`, `UPGRADE_PCT`, `PERIOD_MATCH_SECONDS`.

- [ ] **Step 1: Write the failing tests**

Append to `test_llm_advisor.py`:

```python
def test_update_periods_rolls_over_and_caps():
    periods = {}
    w = {"label": "week", "used_pct": 10.0, "resets_at": 1_000_000.0}
    m.update_periods(periods, "Claude", w)
    m.update_periods(periods, "Claude", dict(w, used_pct=55.0))
    m.update_periods(periods, "Claude", dict(w, used_pct=30.0))   # peak keeps 55
    entry = periods["Claude:week"]
    assert entry["cur_peak"] == 55.0 and entry["done"] == []
    # sub-second jitter must NOT roll the period
    m.update_periods(periods, "Claude", dict(w, resets_at=1_000_000.9, used_pct=60.0))
    assert periods["Claude:week"]["done"] == []
    # a genuine new period rolls the old one into done
    m.update_periods(periods, "Claude", dict(w, resets_at=1_000_000.0 + 7 * 24 * HOUR,
                                             used_pct=2.0))
    entry = periods["Claude:week"]
    assert entry["done"] == [{"end": 1_000_000.0, "peak": 60.0}]
    assert entry["cur_peak"] == 2.0
    # cap
    entry["done"] = [{"end": float(i), "peak": 1.0} for i in range(m.PERIOD_CAP + 5)]
    m.update_periods(periods, "Claude", dict(w, resets_at=1_000_000.0 + 14 * 24 * HOUR,
                                             used_pct=1.0))
    assert len(periods["Claude:week"]["done"]) == m.PERIOD_CAP


def test_update_periods_ignores_windows_without_reset():
    periods = {}
    m.update_periods(periods, "Grok", {"label": "quota", "used_pct": 5.0, "resets_at": None})
    assert periods["Grok:quota"]["cur_peak"] == 5.0
    assert periods["Grok:quota"]["done"] == []


def test_verdict_boundaries():
    assert m.verdict([]) == "unknown"
    assert m.verdict([5.0]) == "unknown"
    assert m.verdict([5.0, 9.9]) == "cancel"
    assert m.verdict([5.0, 39.0]) == "downgrade"
    assert m.verdict([5.0, 41.0]) == "keep"
    assert m.verdict([50.0, 95.0]) == "upgrade"
    assert m.verdict([10.0, 20.0]) == "downgrade"


def test_load_plans_missing_and_malformed():
    with tempfile.TemporaryDirectory() as td:
        assert m.load_plans(Path(td) / "nope.json") == {}
        bad = Path(td) / "bad.json"
        bad.write_text("{not json")
        assert m.load_plans(bad) == {}
        good = Path(td) / "plans.json"
        good.write_text(json.dumps({"Claude": {"plan": "Max",
                                               "monthly_cost": 100, "currency": "USD"}}))
        plans = m.load_plans(good)
        assert plans["Claude"]["monthly_cost"] == 100


def test_subscription_rows():
    periods = {
        "Claude:week": {"cur_end": 9.0, "cur_peak": 50.0,
                        "done": [{"end": 1.0, "peak": 88.0}, {"end": 2.0, "peak": 96.0}]},
        "Claude:5h": {"cur_end": 9.0, "cur_peak": 10.0,
                      "done": [{"end": 1.0, "peak": 12.0}, {"end": 2.0, "peak": 20.0}]},
        "Grok:week": {"cur_end": 9.0, "cur_peak": 3.0,
                      "done": [{"end": 1.0, "peak": 4.0}, {"end": 2.0, "peak": 6.0}]},
    }
    plans = {"Grok": {"plan": "SuperGrok", "monthly_cost": 30, "currency": "USD"}}
    rows = {r["provider"]: r for r in m.subscription_rows(periods, plans)}
    assert rows["Claude"]["label"] == "week"          # billing window preferred
    assert rows["Claude"]["verdict"] == "upgrade"
    assert rows["Claude"]["monthly_cost"] is None
    assert rows["Claude"]["saving"] is None
    g = rows["Grok"]
    assert g["verdict"] == "cancel" and g["peak"] == 6.0 and g["periods"] == 2
    assert g["saving"] == 30 and g["currency"] == "USD"


def test_build_advisor_end_to_end():
    now = 100 * HOUR
    hist = []
    for i in range(12):                       # 12 rising samples -> a usable rate
        hist.append({"ts": i * HOUR, "provider": "Claude", "label": "week",
                     "used_pct": i * 5.0, "resets_at": now + 50 * HOUR})
    for k in range(6):                        # six sessions -> task sizes exist
        base = 200 * HOUR + k * 10 * HOUR
        hist += [{"ts": base, "provider": "Codex", "label": "week", "used_pct": 0.0,
                  "resets_at": now + 50 * HOUR},
                 {"ts": base + (k + 1) * HOUR, "provider": "Codex", "label": "week",
                  "used_pct": 5.0 * (k + 1), "resets_at": now + 50 * HOUR}]
    providers = [
        {"name": "Claude", "status": "ok", "windows": [
            {"label": "week", "used_pct": 55.0, "resets_at": now + 50 * HOUR}]},
        {"name": "Cursor", "status": "not_connected", "windows": []},
    ]
    forecasts = {"Claude": [{"label": "week", "rate": 6.0, "safe_rate": 3.0}]}
    a = m.build_advisor(providers, forecasts, hist, {}, {}, now)
    assert a["rates"]["Claude"]["week"] is not None
    assert a["sizes"] is not None
    assert [r["name"] for r in a["ranked"]] == ["Claude"]
    assert a["recommend"].startswith("Use Claude now")
    assert a["pace"]["Claude"] == "100% over safe pace"
    assert "Cursor" not in a["rates"]
    assert a["subscriptions"] == []
    empty = m.build_advisor([], {}, [], {}, {}, now)
    assert empty["ranked"] == [] and empty["recommend"] is None
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `python3 test_llm_advisor.py`
Expected: FAIL — `AttributeError: ... update_periods`.

- [ ] **Step 3: Implement**

Append to `llm_advisor.py`:

```python
PLANS_FILE = Path.home() / ".config" / "llm-usage" / "plans.json"
PERIOD_CAP = 60                 # completed periods kept per window
PERIOD_MATCH_SECONDS = 300      # resets_at jitters; only a real advance rolls over
MIN_PERIODS = 2
CANCEL_PCT, DOWNGRADE_PCT, UPGRADE_PCT = 10.0, 40.0, 95.0
BILLING_LABELS = ["week", "opus", "~day", "5h"]   # preference order for the report


def update_periods(periods, provider, window):
    """Track peak usage per period; roll finished periods into a capped history."""
    key = f"{provider}:{window['label']}"
    resets_at = window.get("resets_at")
    entry = periods.setdefault(key, {"cur_end": resets_at, "cur_peak": 0.0, "done": []})
    prev_end = entry.get("cur_end")
    if (resets_at and prev_end
            and resets_at > prev_end + PERIOD_MATCH_SECONDS):
        entry["done"].append({"end": prev_end, "peak": entry["cur_peak"]})
        del entry["done"][:-PERIOD_CAP]
        entry["cur_peak"] = window["used_pct"]
        entry["cur_end"] = resets_at
        return
    entry["cur_peak"] = max(entry.get("cur_peak", 0.0), window["used_pct"])
    if resets_at:
        entry["cur_end"] = resets_at


def load_plans(path=None):
    """User-written plan prices. Missing or malformed file is simply no prices."""
    try:
        data = json.loads(Path(path or PLANS_FILE).read_text())
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def verdict(peaks):
    if len(peaks) < MIN_PERIODS:
        return "unknown"
    top = max(peaks)
    if top >= UPGRADE_PCT:
        return "upgrade"
    if top < CANCEL_PCT:
        return "cancel"
    if top < DOWNGRADE_PCT:
        return "downgrade"
    return "keep"


def subscription_rows(periods, plans):
    """One row per provider, using its billing-relevant window."""
    by_provider = {}
    for key, entry in periods.items():
        provider, _, label = key.partition(":")
        by_provider.setdefault(provider, {})[label] = entry
    rows = []
    for provider, labels in sorted(by_provider.items()):
        label = next((l for l in BILLING_LABELS if l in labels), sorted(labels)[0])
        peaks = [d["peak"] for d in labels[label]["done"]]
        plan = plans.get(provider) or {}
        cost = plan.get("monthly_cost")
        v = verdict(peaks)
        rows.append({
            "provider": provider, "label": label, "periods": len(peaks),
            "peak": max(peaks) if peaks else None,
            "avg": (sum(peaks) / len(peaks)) if peaks else None,
            "verdict": v,
            "plan": plan.get("plan"),
            "monthly_cost": cost,
            "currency": plan.get("currency"),
            # only a cancellation has a saving we can state without inventing a price
            "saving": cost if (v == "cancel" and cost is not None) else None,
        })
    return rows


def build_advisor(providers, forecasts, history, periods, plans, now):
    """Everything the dropdown and panel need, computed once per tick."""
    live = [p for p in providers if p.get("status") in ("ok", "stale") and p.get("windows")]
    by_window = {}
    for p in live:
        for w in p["windows"]:
            by_window[(p["name"], w["label"])] = [
                r for r in history
                if r.get("provider") == p["name"] and r.get("label") == w["label"]]
    rates = {}
    for (name, label), samples in by_window.items():
        rates.setdefault(name, {})[label] = typical_rate(samples)
    sizes = task_sizes(list(by_window.values()))
    caps, readiness = {}, {}
    for p in live:
        pr = rates.get(p["name"], {})
        caps[p["name"]] = (provider_capacity(p["windows"], pr, now),
                           any(w["label"].startswith("~") for w in p["windows"]))
        readiness[p["name"]] = provider_readiness(p["windows"], pr, now, sizes)
    ranked = rank_providers(caps)
    best = ranked[0]["name"] if ranked else None
    pace = {}
    for name, fs in (forecasts or {}).items():
        notes = [pace_note(f) for f in fs]
        pace[name] = next((n for n in notes if n), "")
    return {
        "rates": rates,
        "sizes": sizes,
        "ranked": ranked,
        "readiness": readiness,
        "recommend": recommend_line(ranked),
        "readiness_line": readiness_line(readiness.get(best, {})) if best else None,
        "pace": pace,
        "subscriptions": subscription_rows(periods, plans),
    }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `python3 test_llm_advisor.py`
Expected: `all tests passed` (18 tests).

- [ ] **Step 5: Commit**

```bash
git add llm_advisor.py test_llm_advisor.py
git commit -m "Add period roll-up, plan config, and subscription verdicts"
```

---

### Task 4: Widget wiring — compute, store, render, notify

**Files:**
- Modify: `llm_usage.5m.py`
- Modify: `test_llm_usage.py`

**Interfaces:**
- Consumes: `llm_advisor.build_advisor`, `update_periods`, `load_plans`.
- Produces: `state.json` keys `advisor`, `periods`, `advisor_best`, `advisor_notified_day`; two new dropdown rows.

- [ ] **Step 1: Write the failing test**

Append to `test_llm_usage.py` before `if __name__ == "__main__":`

```python
def test_render_shows_advisor_lines():
    now = time.time()
    provs = [{"name": "Claude", "status": "ok", "detail": "", "windows": [
        {"label": "week", "used_pct": 55.0, "resets_at": now + 3600}]}]
    advisor = {"recommend": "Use Codex now (≈9h) · fallback Grok (≈6h)",
               "readiness_line": "Ready for: quick fix ✓ · feature ✗"}
    out = m.render(provs, now, None, None, advisor)
    assert "Use Codex now" in out
    assert "Ready for: quick fix ✓" in out
    plain = m.render(provs, now)
    assert "Use Codex now" not in plain and "Ready for" not in plain
```

- [ ] **Step 2: Run test to verify it fails**

Run: `python3 test_llm_usage.py`
Expected: FAIL — `render() takes 4 positional arguments but 5 were given`.

- [ ] **Step 3: Implement**

At the top of `llm_usage.5m.py`, immediately after the existing `from pathlib import Path` line, add the import bootstrap (SwiftBar runs this file through a symlink, so its real directory must be on `sys.path`):

```python
sys.path.insert(0, str(Path(__file__).resolve().parent))
import llm_advisor
```

Change `render`'s signature from:

```python
def render(providers, now, forecasts=None, switch_hint=None):
```

to:

```python
def render(providers, now, forecasts=None, switch_hint=None, advisor=None):
```

In `render`, the switch-hint block currently reads:

```python
    if switch_hint:
        lines.append("---")
        lines.append(f"{switch_hint} | color=#8ec5ff size=12")
    lines.append("---")
```

Replace with:

```python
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
```

In `main()`, the block that currently reads:

```python
    prune_coach(cache, now)
    cache["forecast"] = forecasts
    cache["switch_hint"] = switch_hint
    save_cache(cache)
    if "--json" in sys.argv:
        print(json.dumps(providers, indent=2))
    else:
        print(render(providers, now, forecasts, switch_hint))
```

becomes:

```python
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
```

- [ ] **Step 4: Verify**

Run: `python3 test_llm_usage.py && python3 test_llm_advisor.py && ./llm_usage.5m.py | tail -12`
Expected: both suites pass. The live dropdown shows a `Use … now (≈…)` line once at least 8 active intervals exist for some provider; on a fresh history it simply omits the advisor rows. Then:

```bash
python3 -c "import json,pathlib;d=json.loads((pathlib.Path.home()/'.cache/llm-usage/state.json').read_text());print(list(d.get('advisor',{})));print(list(d.get('periods',{})))"
```

Expected: advisor keys printed, and one `periods` key per provider window.

- [ ] **Step 5: Commit**

```bash
git add llm_usage.5m.py test_llm_usage.py
git commit -m "Compute advisor each tick and surface it in the dropdown"
```

---

### Task 5: Panel — recommendation and readiness on the provider view

**Files:**
- Modify: `llm_panel.py`
- Modify: `test_llm_panel.py`

**Interfaces:**
- Consumes: `state.json["advisor"]`.
- Produces: `advisor_block(cache) -> dict`, `advisor_strip_text(cache, provider_name) -> tuple[str, str]`.

- [ ] **Step 1: Write the failing tests**

Append to `test_llm_panel.py` before `if __name__ == "__main__":`

```python
def test_advisor_block_and_strip():
    assert m.advisor_block({}) == {}
    assert m.advisor_block({"advisor": {"recommend": "x"}}) == {"recommend": "x"}
    cache = {"advisor": {
        "recommend": "Use Codex now (≈9h) · fallback Grok (≈6h)",
        "readiness": {"Claude": {"quick fix": True, "feature": False}},
        "pace": {"Claude": "31% over safe pace"}}}
    head, sub = m.advisor_strip_text(cache, "Claude")
    assert head == "Use Codex now (≈9h) · fallback Grok (≈6h)"
    assert "quick fix ✓" in sub and "feature ✗" in sub
    assert "31% over safe pace" in sub
    assert m.advisor_strip_text({}, "Claude") == ("", "")
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `python3 test_llm_panel.py`
Expected: FAIL — `AttributeError: ... advisor_block`.

- [ ] **Step 3: Implement**

Add these functions in `llm_panel.py` immediately after `forecasts_for`:

```python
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
```

In `main()`'s `render()`, the gauges block ends with this line (the `else` branch that
packs the "no usage data yet" note). Immediately AFTER the whole `if windows: … else: …`
gauges block and BEFORE `mid = tk.Frame(body, bg=BG)`, insert:

```python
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
```

- [ ] **Step 4: Verify**

Run: `python3 test_llm_panel.py && python3 -m py_compile llm_panel.py`
Expected: all pass, clean compile. Do NOT launch the GUI (the controller checks the display).

- [ ] **Step 5: Commit**

```bash
git add llm_panel.py test_llm_panel.py
git commit -m "Show capacity recommendation and readiness in the panel"
```

---

### Task 6: Panel — Subscriptions report view + README

**Files:**
- Modify: `llm_panel.py`
- Modify: `test_llm_panel.py`
- Modify: `README.md`
- Create: `plans.example.json`

**Interfaces:**
- Consumes: `state.json["advisor"]["subscriptions"]`, `advisor_block` from Task 5.
- Produces: `subscription_summary(row) -> tuple[str, str, str]` — `(verdict label, colour, detail)`.

- [ ] **Step 1: Write the failing test**

Append to `test_llm_panel.py`:

```python
def test_subscription_summary():
    label, colour, detail = m.subscription_summary(
        {"provider": "Grok", "label": "week", "periods": 4, "peak": 6.0, "avg": 4.0,
         "verdict": "cancel", "plan": "SuperGrok", "monthly_cost": 30,
         "currency": "USD", "saving": 30})
    assert label == "CANCEL"
    assert "30" in detail and "USD" in detail
    assert colour
    label2, _, detail2 = m.subscription_summary(
        {"provider": "Claude", "label": "week", "periods": 1, "peak": 50.0, "avg": 50.0,
         "verdict": "unknown", "plan": None, "monthly_cost": None,
         "currency": None, "saving": None})
    assert label2 == "UNKNOWN" and "more data" in detail2.lower()
    label3, _, detail3 = m.subscription_summary(
        {"provider": "Codex", "label": "week", "periods": 3, "peak": 30.0, "avg": 20.0,
         "verdict": "downgrade", "plan": "Pro", "monthly_cost": 200,
         "currency": "USD", "saving": None})
    assert label3 == "DOWNGRADE" and "200" in detail3
```

- [ ] **Step 2: Run test to verify it fails**

Run: `python3 test_llm_panel.py`
Expected: FAIL — `AttributeError: ... subscription_summary`.

- [ ] **Step 3: Implement**

Add after `advisor_strip_text` in `llm_panel.py`:

```python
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
```

Add the Report tile to the rail. In `draw_rail`, after the `for i, p in enumerate(PROVIDERS):`
loop finishes (i.e. after `y += 54`), append:

```python
        ridx = len(PROVIDERS)
        sel = state["idx"] == ridx
        _round_rect(rail, 20, y, 64, y + 44, 13,
                    fill="#35c4a8" if sel else "#22262f", outline="", tags="tilereport")
        rail.create_text(42, y + 22, text="$", font=(F, 17, "bold"),
                         fill="#ffffff" if sel else SUB, tags="tilereport")
        rail.tag_bind("tilereport", "<Button-1>", lambda e: select(ridx))
```

Make `render()` branch to the report. Its first lines currently read:

```python
    def render():
        for child in body.winfo_children():
            child.destroy()
        scrollers.clear()
        p = PROVIDERS[state["idx"]]
```

becomes:

```python
    def render():
        for child in body.winfo_children():
            child.destroy()
        scrollers.clear()
        if state["idx"] >= len(PROVIDERS):
            render_report()
            return
        p = PROVIDERS[state["idx"]]
```

Define `render_report` immediately BEFORE `render` (same nesting level, inside `main`):

```python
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
```

- [ ] **Step 4: Create `plans.example.json`**

```json
{
  "Claude": {"plan": "Max 5x", "monthly_cost": 100, "currency": "USD"},
  "Codex": {"plan": "ChatGPT Plus", "monthly_cost": 20, "currency": "USD"},
  "Grok": {"plan": "SuperGrok", "monthly_cost": 30, "currency": "USD"},
  "Gemini": {"plan": "Google AI Pro", "monthly_cost": 20, "currency": "USD"}
}
```

- [ ] **Step 5: Update `README.md`**

Insert this section immediately before the `## Dev` section:

```markdown
## Capacity advisor

The advisor learns, from your own logged history, how fast you burn quota
while actually working and how long your sessions usually run. From that it
answers two questions the raw percentages can't:

- **Which provider now** — `Use Codex now (≈9h) · fallback Grok (≈6h)`,
  ranked by hours of *your* typical work each still has.
- **Can I finish this** — `Ready for: quick fix ✓ · feature ✓ · long run ✗`.
  A task fits if the quota covers it, or if the window refills before you'd
  run out. Task sizes are your own p25/p50/p90 session lengths.

Both appear in the dropdown and on each provider in the panel. Until there is
enough history (8 rising samples, 5 sessions) they are simply omitted.

### Subscription report

The `$` tile in the panel rail shows one row per provider: peak and average
utilization across completed billing periods, and a verdict — **cancel**
(peak under 10%), **downgrade** (under 40%), **upgrade** (hit 95%+), or
**keep**. Period peaks are kept indefinitely, so the verdict sharpens over
months even though raw samples expire after 14 days.

To see money instead of just percentages, copy `plans.example.json` to
`~/.config/llm-usage/plans.json` and put in what you actually pay. Nothing is
guessed and no prices are fetched; without the file you get utilization only.
```

- [ ] **Step 6: Verify**

Run: `python3 test_llm_panel.py && python3 test_llm_advisor.py && python3 test_llm_usage.py && python3 -m py_compile llm_panel.py`
Expected: all three suites pass, clean compile. Do NOT launch the GUI.

- [ ] **Step 7: Commit**

```bash
git add llm_panel.py test_llm_panel.py README.md plans.example.json
git commit -m "Add subscriptions report view and plan price config"
```

---

## Self-Review Notes

- **Spec coverage:** learning rates/sessions/sizes (T1); capacity, both readiness routes, ranking with approximate flag, pace (T2); period roll-up with jitter tolerance, plans.json, verdict table, `build_advisor` (T3); widget compute/store/dropdown/notification with the additive try/except (T4); panel provider strip (T5); Report tile + README + example config (T6).
- **Type consistency:** `rates` is `{provider: {label: rate|None}}` in T3 and consumed as such; `readiness` is `{provider: {task: bool|None}}` in T3, T4 (`.get(prev, {}).get("feature")`) and T5; `subscriptions` rows carry exactly the keys T6's `subscription_summary` reads.
- **Deliberate limits:** `saving` is only populated for `cancel`, because a downgrade's price is unknowable without inventing a tier price — T6's copy says "a cheaper tier likely fits" instead of a number.
- **Known risk:** `build_advisor` re-reads history that `build_forecasts` already loaded (one extra file read per tick, ~2 MB worst case). Acceptable at a 5-minute cadence; noted rather than optimised.
