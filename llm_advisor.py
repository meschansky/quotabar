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
