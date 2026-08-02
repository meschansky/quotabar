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
MAX_INTERVAL = SESSION_GAP  # longer spans aren't attributable work (sleep, downtime)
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
        if hours <= 0 or delta <= 0 or (cur["ts"] - prev["ts"]) > MAX_INTERVAL:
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
