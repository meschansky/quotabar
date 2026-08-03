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


def overall_rate(rates):
    """The user's median working rate across every window we have measured."""
    known = [r for labels in rates.values() for r in labels.values() if r]
    return statistics.median(known) if known else None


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
    """caps = {name: {"capacity","approx","estimated"}} -> best-first list."""
    rows = [dict(v, name=n) for n, v in caps.items() if v.get("capacity") is not None]
    return sorted(rows, key=lambda r: r["capacity"], reverse=True)


def recommend_line(ranked):
    if not ranked:
        return None

    def tag(r):
        bits = []
        if r.get("approx"):
            bits.append("approx")
        if r.get("estimated"):
            bits.append("est.")
        return f" ({', '.join(bits)})" if bits else ""

    best = ranked[0]
    line = f"Use {best['name']} now (≈{fmt_hours(best['capacity'])}){tag(best)}"
    if len(ranked) > 1:
        nxt = ranked[1]
        line += f" · fallback {nxt['name']} (≈{fmt_hours(nxt['capacity'])}){tag(nxt)}"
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
    # Keep the first-seen period end under sub-threshold jitter so rolled-over
    # history records the original boundary (not a drifted resets_at).
    if resets_at and prev_end is None:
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
    all_windows = {}
    for r in history:
        all_windows.setdefault((r.get("provider"), r.get("label")), []).append(r)
    sizes = task_sizes(list(all_windows.values()))
    fallback = overall_rate(rates)
    caps, readiness = {}, {}
    for p in live:
        pr = rates.get(p["name"], {})
        # an unmeasured provider is a candidate, not a disqualification: fall back
        # to how fast this user works generally, and disclose that it's an estimate
        eff = {w["label"]: (pr.get(w["label"]) or fallback) for w in p["windows"]}
        caps[p["name"]] = {
            "capacity": provider_capacity(p["windows"], eff, now),
            "approx": any(w["label"].startswith("~") for w in p["windows"]),
            "estimated": any(pr.get(w["label"]) is None for w in p["windows"]),
        }
        readiness[p["name"]] = provider_readiness(p["windows"], eff, now, sizes)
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
