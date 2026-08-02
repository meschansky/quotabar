# AI Capacity & Subscription Advisor — Design (Pillar 1)

**Date:** 2026-08-03
**Status:** Approved by user (brainstorming session)
**Builds on:** the shipped usage widget, control panel, and usage coach.

## Purpose

The coach answers "will this window last to reset?". The advisor answers the
two questions that follow: **"which AI should I use for what I'm about to do,
and do I have enough capacity to finish?"** — and, over months, **"is this
subscription worth keeping?"**

Three product pillars were identified. This spec covers Pillar 1 only; the
Environment Manager (read-only audit) and Work Analytics get their own
spec/plan cycles afterwards.

## Decisions (from brainstorming)

- Build order: Pillar 1 complete first, then Pillar 2 (read-only), then 3.
- Plan prices come from a user-written `~/.config/llm-usage/plans.json`. No
  built-in price list, no guessing, no network lookups. Missing price →
  utilization-only advice.
- Task sizes are **learned from the user's own history**, not preset.
- The weekly keep/downgrade/cancel report is a **panel view only** — nothing
  written to disk beyond the existing cache.

## Architecture

```
llm_advisor.py   (new, pure functions, stdlib only)
      ▲                      ▲
      │ imported by          │ imported by
llm_usage.5m.py         llm_panel.py
  computes each tick       renders only
  → state.json["advisor"], ["periods"]
```

Both entry points bootstrap the import with
`sys.path.insert(0, str(Path(__file__).resolve().parent))` before
`import llm_advisor`, because SwiftBar runs the widget through a symlink whose
directory is not the repo. All computation happens in the widget tick; the
panel never recomputes (same split the coach uses).

## Learning from history

Input is the existing `history.jsonl`
(`{ts, provider, label, used_pct, resets_at}` per window per tick).

**Typical working rate.** For each provider+label, walk consecutive samples
within one period (reusing `samples_since_reset` semantics), keep intervals
where `used_pct` increased, and compute `Δpct / Δhours` for each. The typical
rate is the **median of active intervals** (rate ≥ 0.5 %/h). Fewer than 8
active intervals → `None` ("still learning").

**Task sizes.** A session is a run of active intervals separated by gaps of
≤ 30 minutes. Session durations across all providers give:

| Class | Duration |
|---|---|
| quick fix | p25 of session durations |
| feature | p50 |
| long agent run | p90 |

Fewer than 5 sessions → task sizes are `None` and readiness reports
"learning your task sizes".

## Capacity and readiness

For one window: `capacity_hours = (100 − used_pct) / typical_rate`.

A window is ready for a task of `task_hours` when either

- `capacity_hours ≥ task_hours` — enough quota outright, or
- `hours_to_reset ≤ capacity_hours` — the window refills before it would run
  dry (the coach's SAFE case), so duration stops mattering.

A provider is ready only if **every** one of its windows is ready; provider
capacity is the **minimum** capacity across its windows.

## Recommendation and pace

Providers are ranked by effective capacity in hours. Excluded: providers whose
status is not `ok`/`stale`. Gemini is ranked but marked approximate (its label
starts with `~`). Output is a primary recommendation plus one fallback:
`Use Codex now (≈9h) · fallback Grok (≈6h)`.

Pace is stated explicitly as the ratio of current rate to the coach's
`safe_rate`: > 1.1 → "N% over safe pace"; < 0.9 → "well within pace";
otherwise "at safe pace".

## Subscription tracking

Raw history still expires at 14 days. Separately, when a window's period rolls
over (its `resets_at` advances past the recorded one), the peak `used_pct`
observed in that period is appended to `state.json` under
`periods[provider:label]` as `{"end": epoch, "peak": pct}`, capped at the most
recent 60 entries per window. These aggregates persist indefinitely — they are
what makes a months-long verdict possible.

Verdicts per provider (using its longest window, i.e. the billing-relevant
one), over the recorded periods:

| Condition | Verdict |
|---|---|
| fewer than 2 completed periods | `unknown` — not enough data yet |
| every peak < 10% | `cancel` |
| every peak < 40% | `downgrade` |
| any peak ≥ 95% | `upgrade` |
| otherwise | `keep` |

`~/.config/llm-usage/plans.json` maps provider name → `{"plan": str,
"monthly_cost": number, "currency": str}`. When a price exists, `cancel` and
`downgrade` verdicts state the monthly saving. Malformed or missing file =
utilization-only verdicts, never an error.

## Surfaces

**Dropdown** gains two lines under the separator: the recommendation, and a
readiness line (`quick fix ✓ · feature ✓ · long run ✗`).

**Panel** gains:
- recommendation + readiness on each provider view;
- a **Report** tile at the bottom of the rail opening an aggregate view: one
  row per provider with periods observed, peak/average utilization, verdict,
  and monthly saving where a price is configured.

**Notification** (one new, debounced exactly like the existing ones): when the
recommended provider changes *because* the previous best dropped below
feature-sized capacity. Keyed per day so it cannot repeat.

## Error handling

Every advisor function is pure and total: missing history, empty lists,
zero rates, and absent `resets_at` all return `None`/"learning" rather than
raising. The widget wraps the advisor block so a failure degrades to the
existing coach output. The panel renders "not enough data yet" for any absent
advisor block. No writes outside `state.json`.

## Testing

`test_llm_advisor.py`, assert-style like the rest of the repo, with canned
history lists and an explicit `now` — no clock mocking, no network, no file
IO except a tmpdir for the plans config. Coverage must include: the
learning thresholds (8 intervals, 5 sessions), session gap splitting, the
two readiness routes, multi-window minimum, ranking with an approximate
provider, each verdict boundary, and a malformed plans.json.

## Out of scope

Environment audit (Pillar 2), analytics (Pillar 3), any write to CLI configs,
any network call, any on-disk report file, and per-project attribution.
