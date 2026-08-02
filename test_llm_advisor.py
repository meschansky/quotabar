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


if __name__ == "__main__":
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("all tests passed")
