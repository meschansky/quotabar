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
    s = S([(0, 10.0), (600, 20.0), (1200, 20.0), (1800, 19.0), (2400, 25.0)])
    got = m.active_intervals(s)
    assert [round(r, 2) for _, _, r in got] == [60.0, 36.0]
    assert got[0][0] == 600 and abs(got[0][1] - (600 / HOUR)) < 1e-9


def test_active_intervals_ignores_cross_period_pairs():
    # a reset (big drop) between two samples must not become a negative interval
    s = S([(0, 90.0), (600, 4.0), (1200, 14.0)])
    got = m.active_intervals(s)
    assert [round(r, 2) for _, _, r in got] == [60.0]


def test_typical_rate():
    assert m.typical_rate([]) is None
    rising = S([(i * 600, i * 5.0) for i in range(4)])
    assert m.typical_rate(rising) is None            # only 3 intervals < MIN_INTERVALS
    many = S([(i * 600, i * 5.0) for i in range(12)])
    assert abs(m.typical_rate(many) - 30.0) < 1e-9   # 5% per 10 min = 30%/h
    idle = S([(i * 600, 42.0) for i in range(12)])
    assert m.typical_rate(idle) is None              # no active intervals at all


def test_sessions_split_on_gaps():
    # two bursts of work separated by a 2h gap
    pairs = [(0, 0.0), (600, 5.0), (1200, 10.0)]
    pairs += [(1200 + 2 * HOUR + i * 600, 10.0 + i * 5.0) for i in range(0, 4)]
    durs = m.sessions(S(pairs))
    assert len(durs) == 2
    assert abs(durs[0] - (1200 / HOUR)) < 1e-9
    assert abs(durs[1] - (1800 / HOUR)) < 1e-9


def test_task_sizes_needs_enough_sessions():
    one = [S([(0, 0.0), (600, 10.0)])]
    assert m.task_sizes(one) is None
    windows = []
    for k in range(6):                     # session k lasts (k+1)*10 minutes
        base = k * 10 * HOUR
        pairs = [(base + j * 600, j * 2.0) for j in range(k + 2)]
        windows.append(S(pairs))
    sizes = m.task_sizes(windows)
    assert set(sizes) == {"quick fix", "feature", "long run"}
    assert sizes["quick fix"] < sizes["feature"] < sizes["long run"]
    assert abs(sizes["long run"] - 1.0) < 0.1        # longest session ≈ 60 min


def test_long_gap_is_not_counted_as_work():
    # lid shut for an hour between two samples: rising, but not an hour of work
    s = S([(0, 10.0), (HOUR, 14.0)])
    assert m.active_intervals(s) == []
    assert m.sessions(s) == []
    # the same 4% rise measured over 20 minutes IS work
    s2 = S([(0, 10.0), (1200, 14.0)])
    assert len(m.active_intervals(s2)) == 1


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
    ranked = m.rank_providers({
        "Claude": {"capacity": 1.0, "approx": False, "estimated": False},
        "Codex": {"capacity": 9.0, "approx": False, "estimated": True},
        "Gemini": {"capacity": 99.0, "approx": True, "estimated": False},
        "Grok": {"capacity": 6.0, "approx": False, "estimated": False},
    })
    assert [r["name"] for r in ranked] == ["Gemini", "Codex", "Grok", "Claude"]
    assert ranked[0]["approx"] is True
    assert ranked[1]["estimated"] is True
    line = m.recommend_line(ranked)
    assert line.startswith("Use Gemini now") and "fallback Codex" in line
    assert "approx" in line
    assert "est." in line                      # the fallback estimate is disclosed
    assert m.recommend_line([]) is None
    assert m.rank_providers({"X": {"capacity": None, "approx": False,
                                   "estimated": False}}) == []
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
        hist.append({"ts": i * 600, "provider": "Claude", "label": "week",
                     "used_pct": i * 5.0, "resets_at": now + 50 * HOUR})
    for k in range(6):                        # six sessions -> task sizes exist
        base = 200 * HOUR + k * 10 * HOUR
        for j in range(k + 2):                # samples 10 min apart within a session
            hist.append({"ts": base + j * 600, "provider": "Codex", "label": "week",
                         "used_pct": j * 2.0, "resets_at": now + 50 * HOUR})
    providers = [
        {"name": "Claude", "status": "ok", "windows": [
            {"label": "week", "used_pct": 55.0, "resets_at": now + 50 * HOUR}]},
        {"name": "Cursor", "status": "not_connected", "windows": []},
    ]
    forecasts = {"Claude": [{"label": "week", "rate": 6.0, "safe_rate": 3.0}]}
    a = m.build_advisor(providers, forecasts, hist, {}, {}, now)
    assert a["rates"]["Claude"]["week"] is not None
    assert a["sizes"] is not None
    # Codex is absent from `providers`, but its logged sessions still describe
    # how long this user works, so they must inform task sizes.
    assert "Codex" not in a["rates"]
    assert [r["name"] for r in a["ranked"]] == ["Claude"]
    assert a["recommend"].startswith("Use Claude now")
    assert a["pace"]["Claude"] == "100% over safe pace"
    assert "Cursor" not in a["rates"]
    assert a["subscriptions"] == []
    empty = m.build_advisor([], {}, [], {}, {}, now)
    assert empty["ranked"] == [] and empty["recommend"] is None


def test_overall_rate_and_unmeasured_providers_are_still_ranked():
    assert m.overall_rate({}) is None
    assert m.overall_rate({"Claude": {"5h": 14.0, "week": None}}) == 14.0
    assert m.overall_rate({"A": {"w": 10.0}, "B": {"w": 20.0}}) == 15.0
    now = 100 * HOUR
    hist = [{"ts": i * 600, "provider": "Claude", "label": "5h",
             "used_pct": i * 2.0, "resets_at": now + 4 * HOUR} for i in range(12)]
    providers = [
        {"name": "Claude", "status": "ok", "windows": [
            {"label": "5h", "used_pct": 80.0, "resets_at": now + 4 * HOUR}]},
        {"name": "Codex", "status": "ok", "windows": [        # never used, no rate
            {"label": "week", "used_pct": 3.0, "resets_at": now + 100 * HOUR}]},
    ]
    a = m.build_advisor(providers, {}, hist, {}, {}, now)
    names = [r["name"] for r in a["ranked"]]
    assert names == ["Codex", "Claude"], names   # the idle provider wins
    codex = next(r for r in a["ranked"] if r["name"] == "Codex")
    assert codex["estimated"] is True
    assert a["rates"]["Codex"]["week"] is None   # still honest about what was measured
    assert "est." in a["recommend"]
    # with nothing measured anywhere there is no recommendation at all
    blank = m.build_advisor(providers, {}, [], {}, {}, now)
    assert blank["ranked"] == [] and blank["recommend"] is None


if __name__ == "__main__":
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("all tests passed")
