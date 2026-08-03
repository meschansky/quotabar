#!/usr/bin/env python3
"""Derive the Swift parity fixtures from the Python reference implementation.

Golden values are *computed* by llm_usage.5m.py and llm_advisor.py rather than
written by hand, so the Swift port is compared against what the shipping
implementation actually does — not against someone's reading of it.

All inputs are synthetic: no credentials, no real session content, no personal
paths. Timestamps are fixed constants so regenerating produces a stable file.

This is the only thing in the project that reads `python-widget/`. The generated
JSON is committed, so the Swift tests keep passing after that directory is
deleted — only regeneration would stop working, and by then there is nothing
left to stay in parity with.

    python3 NativeApp/LLMUsageTests/Fixtures/generate_fixtures.py
"""
import importlib.util
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO_ROOT = HERE.parents[2]
# The reference implementation the golden values come from.
ROOT = REPO_ROOT / "python-widget"


def _load(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / filename)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


adv = _load("llm_advisor", "llm_advisor.py")
usage = _load("llm_usage", "llm_usage.5m.py")

# A fixed "now" so the fixture is byte-stable across regenerations.
NOW = 1785715200.0          # 2026-08-03 00:00:00 UTC
HOUR = 3600.0
MINUTE = 60.0


# ---------- builders ----------

def sample(ts, pct, resets_at=None, provider="Claude", label="5h"):
    return {"ts": ts, "provider": provider, "label": label,
            "used_pct": pct, "resets_at": resets_at}


def ramp(start_ts, start_pct, rate_per_hour, count, step=10 * MINUTE,
         resets_at=None, provider="Claude", label="5h"):
    """`count` samples `step` apart rising at `rate_per_hour` percent/hour."""
    return [sample(start_ts + i * step,
                   start_pct + rate_per_hour * (i * step) / HOUR,
                   resets_at, provider, label)
            for i in range(count)]


def window(label, pct, resets_at=None):
    return {"label": label, "used_pct": pct, "resets_at": resets_at,
            "approximate": label.startswith("~")}


def snapshot(name, windows, status="ok", detail="", fetched_at=NOW):
    return {"name": name, "windows": windows, "status": status,
            "detail": detail, "fetched_at": fetched_at}


def strip(w):
    """Python's provider windows carry no `approximate` key."""
    return {k: v for k, v in w.items() if k != "approximate"}


# ---------- provider-snapshots.json ----------

PROVIDER_SNAPSHOTS = [
    snapshot("Claude", [window("5h", 41.0, NOW + 2 * HOUR),
                        window("week", 63.5, NOW + 3 * 24 * HOUR),
                        window("opus", 12.0, NOW + 3 * 24 * HOUR)]),
    snapshot("Codex", [window("5h", 18.0, NOW + 4 * HOUR),
                       window("week", 22.5, NOW + 5 * 24 * HOUR)],
             detail="as of 2h ago"),
    snapshot("Grok", [window("week", 55.0, NOW + 2 * 24 * HOUR)]),
    snapshot("Gemini", [window("~day", 30.0, NOW + 11 * HOUR)],
             detail="~300/1000 reqs today (approx)"),
    snapshot("Codex", [], status="not_connected", detail="codex CLI not found"),
    snapshot("Grok", [], status="error", detail="no billing info in grok logs"),
    snapshot("Claude", [window("5h", 41.0, NOW + 2 * HOUR)],
             status="stale", detail="stale 12m"),
]


# ---------- forecast cases ----------

def forecast_case(name, win, samples, now=NOW, prev=None):
    got = usage.forecast(strip(win), [dict(s) for s in samples], now, prev)
    return {"name": name, "window": win, "samples": samples, "now": now,
            "previous_state": prev, "expected": got}


# A 15-minute span is the minimum trusted slope, so cases use >= 20 minutes.
SAFE_SAMPLES = ramp(NOW - 2 * HOUR, 20.0, 3.0, 13, resets_at=NOW + 4 * HOUR)
HOT_SAMPLES = ramp(NOW - HOUR, 60.0, 30.0, 7, resets_at=NOW + 2 * HOUR)

FORECAST_CASES = [
    forecast_case("gathering: no samples", window("5h", 10.0, NOW + HOUR), []),
    forecast_case("gathering: single sample", window("5h", 10.0, NOW + HOUR),
                  [sample(NOW - 10 * MINUTE, 10.0, NOW + HOUR)]),
    forecast_case("gathering: span under 15 minutes",
                  window("5h", 13.0, NOW + HOUR),
                  [sample(NOW - 8 * MINUTE, 10.0, NOW + HOUR),
                   sample(NOW, 13.0, NOW + HOUR)]),
    forecast_case("safe: slow burn, distant reset",
                  window("5h", 56.0, NOW + 4 * HOUR), SAFE_SAMPLES),
    forecast_case("unsafe: fast burn, near reset",
                  window("5h", 90.0, NOW + 2 * HOUR), HOT_SAMPLES),
    forecast_case("hysteresis: previous state SAFE holds",
                  window("5h", 90.0, NOW + 2 * HOUR), HOT_SAMPLES, prev="SAFE"),
    forecast_case("hysteresis: previous state UNSAFE holds",
                  window("5h", 56.0, NOW + 4 * HOUR), SAFE_SAMPLES, prev="UNSAFE"),
    forecast_case("no reset time: idle rate is safe",
                  window("week", 12.0, None),
                  ramp(NOW - 6 * HOUR, 12.0, 0.0, 13, step=30 * MINUTE)),
    forecast_case("no reset time: busy rate is tight",
                  window("week", 40.0, None),
                  ramp(NOW - 6 * HOUR, 10.0, 5.0, 13, step=30 * MINUTE)),
    # a >5 point drop means the period reset: only the tail may inform the rate
    forecast_case("reset drop discards the earlier period",
                  window("5h", 24.0, NOW + 3 * HOUR),
                  ramp(NOW - 5 * HOUR, 70.0, 6.0, 5, resets_at=NOW - 2 * HOUR)
                  + ramp(NOW - 2 * HOUR, 4.0, 10.0, 13, resets_at=NOW + 3 * HOUR)),
    # resets_at advancing by more than RESET_ADVANCE_SECONDS is also a reset
    forecast_case("reset rollover without a usage drop",
                  window("week", 30.0, NOW + 5 * 24 * HOUR),
                  ramp(NOW - 5 * HOUR, 26.0, 1.0, 5, resets_at=NOW - 3 * HOUR)
                  + ramp(NOW - 3 * HOUR, 28.0, 1.0, 13,
                         resets_at=NOW + 5 * 24 * HOUR)),
    # sub-second/sub-minute jitter in resets_at must NOT read as a new period
    forecast_case("reset jitter is not a rollover",
                  window("5h", 50.0, NOW + 2 * HOUR),
                  [sample(NOW - 2 * HOUR + i * 10 * MINUTE,
                          30.0 + i * 1.7, NOW + 2 * HOUR + (i % 3) * 0.4)
                   for i in range(13)]),
]


# ---------- learning cases ----------

def rate_case(name, samples):
    return {"name": name, "samples": samples,
            "expected": adv.typical_rate([dict(s) for s in samples])}


WORKING = ramp(NOW - 3 * HOUR, 10.0, 6.0, 13)
IDLE = ramp(NOW - 3 * HOUR, 10.0, 0.1, 13)
# a gap longer than MAX_INTERVAL is sleep or downtime, not attributable work
GAPPED = (ramp(NOW - 30 * HOUR, 10.0, 6.0, 5)
          + ramp(NOW - 3 * HOUR, 40.0, 6.0, 5))

TYPICAL_RATE_CASES = [
    rate_case("too few active intervals", ramp(NOW - HOUR, 10.0, 6.0, 4)),
    rate_case("steady working rate", WORKING),
    rate_case("idle burn is below the active threshold", IDLE),
    rate_case("a long gap is not counted as work", GAPPED),
]

SESSION_CASES = [
    {"name": "one continuous session", "samples": WORKING,
     "expected": adv.sessions([dict(s) for s in WORKING])},
    {"name": "a long quiet gap splits sessions", "samples": GAPPED,
     "expected": adv.sessions([dict(s) for s in GAPPED])},
]


# Deliberately unequal lengths: identical sessions would make p25 == p50 == p90
# and a broken percentile would still match.
SESSION_LENGTHS = [4, 7, 13, 19, 25, 31, 37]


def _session_groups(n):
    """n separate working stretches of differing length, each a day apart."""
    return [ramp(NOW - (n - i) * 24 * HOUR, 5.0, 6.0, SESSION_LENGTHS[i])
            for i in range(n)]


TASK_SIZE_CASES = [
    {"name": "fewer than five sessions", "sample_groups": _session_groups(3),
     "expected": adv.task_sizes([[dict(s) for s in g]
                                 for g in _session_groups(3)])},
    {"name": "enough sessions to learn task sizes",
     "sample_groups": _session_groups(7),
     "expected": adv.task_sizes([[dict(s) for s in g]
                                 for g in _session_groups(7)])},
]


# ---------- capacity, readiness, ranking ----------

CAPACITY_CASES = [
    {"name": "no rate is unknowable", "window": window("5h", 40.0), "rate": None,
     "expected": adv.capacity_hours(strip(window("5h", 40.0)), None)},
    {"name": "zero rate is unknowable", "window": window("5h", 40.0), "rate": 0.0,
     "expected": adv.capacity_hours(strip(window("5h", 40.0)), 0.0)},
    {"name": "sixty percent left at six per hour", "window": window("5h", 40.0),
     "rate": 6.0, "expected": adv.capacity_hours(strip(window("5h", 40.0)), 6.0)},
    {"name": "a full window has no capacity", "window": window("5h", 100.0),
     "rate": 6.0, "expected": adv.capacity_hours(strip(window("5h", 100.0)), 6.0)},
]

_READY_WIN = window("5h", 40.0, NOW + 30 * MINUTE)
WINDOW_READY_CASES = [
    {"name": "fits on remaining quota", "window": window("5h", 40.0, NOW + 8 * HOUR),
     "rate": 6.0, "now": NOW, "task_hours": 2.0,
     "expected": adv.window_ready(strip(window("5h", 40.0, NOW + 8 * HOUR)),
                                  6.0, NOW, 2.0)},
    {"name": "does not fit on quota but the window refills first",
     "window": _READY_WIN, "rate": 60.0, "now": NOW, "task_hours": 4.0,
     "expected": adv.window_ready(strip(_READY_WIN), 60.0, NOW, 4.0)},
    {"name": "neither route allows the task",
     "window": window("5h", 90.0, NOW + 4 * HOUR), "rate": 60.0, "now": NOW,
     "task_hours": 4.0,
     "expected": adv.window_ready(strip(window("5h", 90.0, NOW + 4 * HOUR)),
                                  60.0, NOW, 4.0)},
    {"name": "unknown rate gives an unknown verdict",
     "window": window("5h", 10.0, NOW + 4 * HOUR), "rate": None, "now": NOW,
     "task_hours": 1.0,
     "expected": adv.window_ready(strip(window("5h", 10.0, NOW + 4 * HOUR)),
                                  None, NOW, 1.0)},
]

_CAPS = {
    "Claude": {"capacity": 2.5, "approx": False, "estimated": False},
    "Codex": {"capacity": 9.0, "approx": False, "estimated": True},
    "Gemini": {"capacity": 11.0, "approx": True, "estimated": True},
    "Grok": {"capacity": None, "approx": False, "estimated": False},
}
RANKING_CASES = [
    {"name": "best capacity first, unknowable providers excluded",
     "capacities": _CAPS, "expected": adv.rank_providers(_CAPS)},
]


# ---------- periods and subscriptions ----------

def period_case(name, updates):
    periods = {}
    for provider, win in updates:
        adv.update_periods(periods, provider, strip(win))
    return {"name": name,
            "updates": [{"provider": p, "window": w} for p, w in updates],
            "expected": periods}


WEEK = 7 * 24 * HOUR
PERIOD_CASES = [
    period_case("peak rises within one period", [
        ("Claude", window("week", 10.0, NOW + WEEK)),
        ("Claude", window("week", 44.0, NOW + WEEK)),
        ("Claude", window("week", 31.0, NOW + WEEK)),
    ]),
    period_case("sub-threshold jitter keeps the original period end", [
        ("Claude", window("week", 10.0, NOW + WEEK)),
        ("Claude", window("week", 20.0, NOW + WEEK + 120.0)),
        ("Claude", window("week", 30.0, NOW + WEEK - 90.0)),
    ]),
    period_case("a real advance rolls the period over", [
        ("Claude", window("week", 10.0, NOW + WEEK)),
        ("Claude", window("week", 62.0, NOW + WEEK)),
        ("Claude", window("week", 3.0, NOW + 2 * WEEK)),
        ("Claude", window("week", 8.0, NOW + 2 * WEEK)),
    ]),
    period_case("a window with no reset time is still tracked", [
        ("Grok", window("week", 15.0, None)),
        ("Grok", window("week", 25.0, None)),
    ]),
]

VERDICT_CASES = [
    {"name": f"peaks={peaks}", "peaks": peaks, "expected": adv.verdict(peaks)}
    for peaks in ([], [50.0], [9.99, 4.0], [10.0, 4.0], [39.99, 5.0],
                  [40.0, 5.0], [94.99, 5.0], [95.0, 5.0], [100.0, 99.0])
]


def _done(*peaks, end=NOW):
    return [{"end": end - (len(peaks) - i) * WEEK, "peak": p}
            for i, p in enumerate(peaks)]


SUBSCRIPTION_PERIODS = {
    "Claude:week": {"cur_end": NOW + WEEK, "cur_peak": 30.0,
                    "done": _done(88.0, 96.0, 91.0)},
    "Claude:5h": {"cur_end": NOW + HOUR, "cur_peak": 10.0, "done": _done(20.0)},
    "Codex:week": {"cur_end": NOW + WEEK, "cur_peak": 5.0,
                   "done": _done(6.0, 8.0, 4.0)},
    "Grok:week": {"cur_end": NOW + WEEK, "cur_peak": 20.0,
                  "done": _done(22.0, 35.0)},
    "Gemini:~day": {"cur_end": NOW + HOUR, "cur_peak": 60.0,
                    "done": _done(58.0, 61.0, 70.0)},
}
SUBSCRIPTION_PLANS = {
    "Claude": {"plan": "Max 20x", "monthly_cost": 200.0, "currency": "USD"},
    "Codex": {"plan": "Plus", "monthly_cost": 20.0, "currency": "USD"},
}
SUBSCRIPTION_CASES = [
    {"name": "verdicts and savings across providers",
     "periods": SUBSCRIPTION_PERIODS, "plans": SUBSCRIPTION_PLANS,
     "expected": adv.subscription_rows(SUBSCRIPTION_PERIODS, SUBSCRIPTION_PLANS)},
    {"name": "no configured prices leaves utilization only",
     "periods": SUBSCRIPTION_PERIODS, "plans": {},
     "expected": adv.subscription_rows(SUBSCRIPTION_PERIODS, {})},
]


# ---------- end to end ----------

def _advisor_case():
    providers = [
        # Claude's week window is nearly spent with its reset days away, so the
        # longest task must come out unready while the shorter ones stay ready.
        snapshot("Claude", [window("5h", 72.0, NOW + 90 * MINUTE),
                            window("week", 94.0, NOW + 4 * 24 * HOUR)]),
        snapshot("Codex", [window("5h", 12.0, NOW + 3 * HOUR),
                           window("week", 18.0, NOW + 5 * 24 * HOUR)]),
        snapshot("Gemini", [window("~day", 25.0, NOW + 10 * HOUR)]),
        snapshot("Grok", [], status="not_connected", detail="grok CLI not found"),
    ]
    history = []
    for day, count in enumerate(SESSION_LENGTHS[:6]):
        base = NOW - (6 - day) * 24 * HOUR
        history += ramp(base, 5.0, 7.0, count, resets_at=base + 5 * HOUR,
                        provider="Claude", label="5h")
        history += ramp(base, 5.0, 2.0, count, resets_at=base + 7 * 24 * HOUR,
                        provider="Claude", label="week")
        history += ramp(base + HOUR, 2.0, 4.0, count, resets_at=base + 5 * HOUR,
                        provider="Codex", label="5h")
    periods = {k: json.loads(json.dumps(v))
               for k, v in SUBSCRIPTION_PERIODS.items()}
    py_providers = [{**p, "windows": [strip(w) for w in p["windows"]]}
                    for p in providers]
    forecasts = {
        p["name"]: [usage.forecast(
            w, [dict(s) for s in history
                if s["provider"] == p["name"] and s["label"] == w["label"]],
            NOW) for w in p["windows"]]
        for p in py_providers if p["status"] in ("ok", "stale") and p["windows"]
    }
    expected = adv.build_advisor(py_providers, forecasts,
                                 [dict(s) for s in history],
                                 periods, SUBSCRIPTION_PLANS, NOW)
    return {"name": "six days of history across three providers",
            "providers": providers, "history": history, "now": NOW,
            "periods": {k: json.loads(json.dumps(v))
                        for k, v in SUBSCRIPTION_PERIODS.items()},
            "plans": SUBSCRIPTION_PLANS, "expected": expected}


# ---------- statistics ----------

PERCENTILE_CASES = [
    {"name": f"p{p} of {values}", "values": values, "p": float(p),
     "expected": adv.percentile(values, p)}
    for values, p in [([], 50), ([7.0], 50), ([1.0, 2.0, 3.0, 4.0], 50),
                      ([1.0, 2.0, 3.0, 4.0], 25), ([1.0, 2.0, 3.0, 4.0], 90),
                      ([4.0, 1.0, 3.0, 2.0], 0), ([4.0, 1.0, 3.0, 2.0], 100)]
]


# ---------- provider payloads ----------
#
# Sanitized shapes only: the field layout each CLI writes, with invented values.
# No real credentials, session content, project names or paths.

CLAUDE_USAGE = {
    "five_hour": {"utilization": 62, "resets_at": "2026-08-02T12:00:00Z"},
    "seven_day": {"utilization": 41.5, "resets_at": "2026-08-05T00:00:00+00:00"},
    "seven_day_opus": {"utilization": 3.25,
                       "resets_at": "2026-08-05T00:00:00.123456+00:00"},
    "unrecognised_window": {"foo": 1},
}

CODEX_LINES = [
    "not json at all",
    "{}",
    json.dumps({"timestamp": "2026-08-02T06:00:00.000Z", "type": "event_msg",
                "payload": {"type": "token_count", "rate_limits": {
                    "primary": {"used_percent": 4.0, "window_minutes": 10080,
                                "resets_at": 1786260000},
                    "secondary": {"used_percent": 9.0, "window_minutes": 300,
                                  "resets_at": 1786060000}}}}),
    json.dumps({"timestamp": "2026-08-02T07:52:22.523Z", "type": "event_msg",
                "payload": {"type": "token_count", "rate_limits": {
                    "primary": {"used_percent": 11.0, "window_minutes": 10080,
                                "resets_at": 1786260686},
                    "secondary": {"used_percent": 44.5, "window_minutes": 300,
                                  "resets_at": 1786060686}}, "info": {}}}),
]

GROK_LINES = [
    "some unrelated log line",
    json.dumps({"ts": "2026-08-01T10:00:00.000Z", "lvl": "info",
                "msg": "billing: fetched credits config",
                "ctx": {"config": {"creditUsagePercent": 12.0,
                                   "currentPeriod": {
                                       "type": "USAGE_PERIOD_TYPE_WEEKLY",
                                       "start": "2026-07-27T15:10:56.996154+00:00",
                                       "end": "2026-08-03T15:10:56.996154+00:00"}}}}),
    json.dumps({"ts": "2026-08-02T14:36:13.424Z", "lvl": "info",
                "msg": "billing: fetched credits config",
                "ctx": {"config": {"creditUsagePercent": 33.0,
                                   "currentPeriod": {
                                       "type": "USAGE_PERIOD_TYPE_WEEKLY",
                                       "start": "2026-07-27T15:10:56.996154+00:00",
                                       "end": "2026-08-03T15:10:56.996154+00:00"}}}}),
    "another unrelated line",
]

GEMINI_LOGS = [
    {"type": "user", "timestamp": "2026-08-02T09:00:00.000Z"},
    {"type": "user", "timestamp": "2026-08-01T09:00:00.000Z"},
    {"type": "model", "timestamp": "2026-08-02T09:00:01.000Z"},
    {"type": "user", "timestamp": "2026-08-02T10:00:00.000Z"},
]


def _gauge_cases():
    """The panel's own segment colours, so the native gauge cannot drift."""
    panel = _load("llm_panel", "llm_panel.py")
    return {
        "segments": [
            {"percent": pct, "expected": panel.gauge_segments(pct)}
            for pct in [0.0, 0.1, 6.25, 12.5, 33.3, 50.0, 64.0, 85.0, 99.9, 100.0,
                        150.0, -5.0]
        ],
        "dots": [
            {"percent": pct, "expected": panel.dot_color(pct)}
            for pct in [0.0, 59.9, 60.0, 84.9, 85.0, 100.0]
        ],
        "dot_unknown": panel.dot_color(None),
        "brand_colors": {p["name"]: p["color"] for p in panel.PROVIDERS},
    }


def _provider_cases():
    claude = usage.map_claude_usage(CLAUDE_USAGE)
    codex_windows, codex_ts = usage.parse_codex_rate_limits(CODEX_LINES)
    grok_windows, grok_ts = usage.parse_grok_billing(GROK_LINES)
    return {
        "claude": {"expected": claude},
        "codex": {"expected": {"windows": codex_windows, "timestamp": codex_ts}},
        "grok": {"expected": {"windows": grok_windows, "timestamp": grok_ts}},
        "gemini": {"today": "2026-08-02",
                   "expected": usage.count_gemini_today([GEMINI_LOGS], "2026-08-02")},
        "iso_timestamps": [
            {"text": text, "expected": usage.iso_to_epoch(text)}
            for text in ["2026-08-02T12:00:00Z",
                         "2026-08-05T00:00:00+00:00",
                         "2026-08-05T00:00:00.123456+00:00",
                         "2026-08-02T07:52:22.523Z",
                         "2026-08-03T15:10:56.996154+00:00"]
        ],
    }


def main():
    (HERE / "provider-snapshots.json").write_text(
        json.dumps(PROVIDER_SNAPSHOTS, indent=2) + "\n")
    (HERE / "claude-usage.json").write_text(json.dumps(CLAUDE_USAGE, indent=2) + "\n")
    (HERE / "codex-session.jsonl").write_text("\n".join(CODEX_LINES) + "\n")
    (HERE / "grok-log.jsonl").write_text("\n".join(GROK_LINES) + "\n")
    (HERE / "gemini-logs.json").write_text(json.dumps(GEMINI_LOGS, indent=2) + "\n")
    (HERE / "provider-cases.json").write_text(
        json.dumps(_provider_cases(), indent=2) + "\n")
    (HERE / "palette-cases.json").write_text(
        json.dumps(_gauge_cases(), indent=2) + "\n")
    cases = {
        "generated_by": "NativeApp/LLMUsageTests/Fixtures/generate_fixtures.py",
        "reference": ["llm_usage.5m.py", "llm_advisor.py"],
        "now": NOW,
        "percentile": PERCENTILE_CASES,
        "forecast": FORECAST_CASES,
        "typical_rate": TYPICAL_RATE_CASES,
        "sessions": SESSION_CASES,
        "task_sizes": TASK_SIZE_CASES,
        "capacity": CAPACITY_CASES,
        "window_ready": WINDOW_READY_CASES,
        "ranking": RANKING_CASES,
        "periods": PERIOD_CASES,
        "verdict": VERDICT_CASES,
        "subscriptions": SUBSCRIPTION_CASES,
        "build_advisor": [_advisor_case()],
    }
    (HERE / "advisor-cases.json").write_text(json.dumps(cases, indent=2) + "\n")
    counts = {k: len(v) for k, v in cases.items() if isinstance(v, list)}
    print(f"provider-snapshots.json: {len(PROVIDER_SNAPSHOTS)} snapshots")
    print(f"advisor-cases.json: {counts}")


if __name__ == "__main__":
    main()
