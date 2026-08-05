# Adaptive Spike Guard Design

**Status:** Approved through brainstorming on 2026-08-05

## Summary

Adaptive Spike Guard is an optional, local QuotaBar feature that detects a
sustained, unusually fast increase in Claude or Codex quota consumption,
explains the likely local contributors, forecasts the near-term impact, and
recommends the safest next action.

It is deliberately not a fixed threshold alarm. The detector compares the
current provider/window burn against the user's own history for the same quota
window and similar time-to-reset phase. A notification is allowed only after
the anomaly is sustained, consumes a meaningful amount of quota, and has fresh
local session evidence. Brief bursts, estimated usage, stale evidence, and
insufficient history fail closed.

QuotaBar never stops, pauses, launches, or controls another CLI. The strongest
action it offers is a local explanation, navigation to a safer provider, or a
copied one-sentence switch suggestion.

## User problem

QuotaBar already answers:

- how much quota is used;
- whether the quota will last until reset;
- which provider has safe remaining capacity;
- which activity categories consumed the quota;
- which subscriptions are earning their price.

It does not yet answer the urgent live-work question:

> Why is my quota disappearing much faster than normal, which local work is
> likely contributing, and what should I do before the window is damaged?

This affects both foreground sessions and parallel/background agents. A high
percentage warning often arrives too late, while a raw burn-rate alert cannot
distinguish normal intensive work from an abnormal runaway pattern.

## Product principles

1. **Explain and recommend.** Every alert says what changed, how unusual it is,
   the likely near-term consequence, and the safest next action.
2. **Adaptive, not manually tuned.** The user's own measured history supplies
   the baseline.
3. **Sustained, not twitchy.** A single sample or short burst never alerts.
4. **Conservative under uncertainty.** Missing history, estimated usage, stale
   evidence, parse failure, or reset ambiguity suppresses the alert.
5. **Local and privacy-bounded.** Project display names and session identifiers
   remain in memory. Only aggregate spike metadata may be persisted.
6. **Read-only and advisory.** QuotaBar never controls a CLI process or modifies
   a project.
7. **Independent consent.** Spike Guard is off by default and does not enable or
   disable Activity Breakdown, Context evidence, Continuity, or global alerts.

## Supported providers

The initial release supports Claude and Codex because QuotaBar has both measured
quota values and bounded local activity adapters for those providers.

Grok and Gemini do not produce Spike Guard assessments in the initial release.
QuotaBar must not infer projects or sessions from billing-only data. An
approximate window is never alertable, even if it belongs to a future supported
provider.

## User experience

### Layer 1: private system notification

The notification contains no project name, path, activity excerpt, or session
identifier. Example:

> **Claude usage spike**  
> 12% used in 9 minutes - 3.8x your normal pace. Three local sessions may be
> contributing. Open QuotaBar to inspect.

The notification is delivered only when global alerts, provider alerts, and
Spike Guard are all enabled.

### Layer 2: explanation and recommendation

An active Spike Guard card appears:

- above the provider rows in the menu-bar popover; and
- between the quota-window cards and History on the affected provider page.

The card shows:

- observed quota change and duration;
- the multiplier versus the personal baseline;
- the current and baseline rates;
- projected percentage in 30 minutes if the pace continues;
- number of likely sessions and projects;
- dominant Activity Breakdown category when confidence is sufficient;
- a recommendation using the current advisor ranking.

Example:

> **Sustained spike - high confidence**  
> Claude used 12% in 9 minutes, 3.8x your usual pace. At this pace the 5-hour
> window may reach 92% in 34 minutes. Three sessions across two projects are
> likely contributing, mostly Build & edit. Pause background Claude work and
> start new coding work in Codex, which has about 8.4 hours available.

The card must use "likely" or "may" for project attribution. QuotaBar cannot
measure exact quota per session and must never assign a percentage to a project.

### Layer 3: local inspection

Inspect expands the card in place. It shows at most five project rows, ordered
by likely contribution:

- bounded project display name;
- active session count;
- last activity age;
- dominant activity category;
- qualitative likelihood: likely major contributor or possible contributor.

Project names are not shown in notifications, diagnostics, export files, or
persisted spike history.

### Actions

- **Inspect:** expand the transient contributor list.
- **Expected:** acknowledge the current event and suppress it until the pace
  normalizes or the window resets. It does not permanently lower sensitivity.
- **Remind in 10m:** alert again only if the same spike remains active after ten
  minutes.
- **Silence until reset:** suppress Spike Guard for that provider/window/reset.
- **View safer provider:** navigate to the recommended provider page.
- **Copy switch guidance:** copy one aggregate-only sentence naming the current
  and recommended providers; never include project names or prompt content.

QuotaBar offers no Stop, Pause, Kill, Resume, or Run action.

## Detection model

### Window identity

Every assessment is isolated by:

- provider;
- quota-window label;
- reset timestamp, with `nil` represented explicitly.

A reset timestamp advance, a usage drop larger than
`ForecastEngine.resetDrop`, or a different provider/window identity closes the
prior tracker. Evidence from different reset periods is never combined.

### Comparable reset phase

Historical observations are compared within the same time-to-reset phase:

- early: more than two-thirds of the nominal window remains;
- middle: one-third to two-thirds remains;
- late: less than one-third remains.

Nominal durations are 5 hours for `5h`, 7 days for `week` and `opus`, and the
existing forecast default lookback is used only as a fallback for an unknown
label. A window without a future reset time is not alertable.

### Baseline

For one provider, label, and reset phase, build rate observations from adjacent
measured samples that:

- have the same reset identity;
- are one to thirty minutes apart;
- have a finite, positive quota delta;
- do not cross a detected reset;
- fall inside the existing 14-day history retention;
- end before the current watch interval begins.

The baseline requires at least eight valid rate observations spanning at least
two local calendar days. It records the median and 90th-percentile rate. Project
or activity information is never part of the baseline.

### Current observation

The current observation uses samples from the active reset period. It requires:

- at least three successful samples;
- a span of at least five minutes;
- no span longer than thirty minutes;
- a finite positive delta;
- at least 3 percentage points consumed during the candidate event.

The anomaly threshold is:

```text
current rate >= max(
  2.5 * baseline median,
  1.25 * baseline p90,
  0.5 percent per hour
)
```

This combines a personal multiplier, a high-normal guard, and an absolute noise
floor.

### State machine

- **disabled:** consent is off.
- **warmingUp:** fewer than eight comparable rate observations or fewer than two
  active days.
- **normal:** evidence is healthy and the anomaly threshold is not met.
- **watching:** the threshold and 3% impact are met, but the condition has not
  remained true for five minutes across at least two evaluations.
- **active:** the same window remains anomalous for at least five minutes and
  has fresh contributor evidence.
- **cooldown:** the event was acknowledged or its pace fell below the rearm
  threshold.
- **unavailable:** measured history or activity evidence failed for this refresh.

An active event returns to normal only after two consecutive successful
evaluations below `1.5 * baseline median`, or when the reset changes. A renewed
surge after normalization creates a new event.

### Evidence freshness and contributor ranking

An alert requires a successful Claude or Codex evidence batch with at least one
session active during the last ten minutes. If evidence is missing or stale,
the UI may show a quiet provider-level "Unusual pace" watching state but no
system notification and no confident project claim.

Each activity adapter emits transient session evidence containing only:

- provider;
- an in-memory, launch-scoped session key;
- the final path component of the project directory, capped at 80 characters;
- last activity timestamp;
- latest activity category and confidence.

Full paths, raw session IDs, prompt text, assistant text, thinking, commands,
and tool payloads never enter this model.

Contributors are grouped by project display name and ranked by:

1. most recent activity;
2. number of active sessions;
3. stable alphabetical tie-break.

The ranking is evidence of correlation, not exact quota causation.

## Recommendation policy

The recommendation starts with the safest action available:

1. If more than one session is active, recommend reviewing or pausing background
   work outside QuotaBar.
2. Choose the first provider in `AdvisorSummary.ranked` that is not the spiking
   provider, is enabled, is not approximate, and has usable capacity.
3. If a safe alternative exists, recommend starting new work there and show its
   estimated capacity disclosure exactly as the existing advisor does.
4. If no safe alternative exists, recommend reducing parallel work and watching
   the reset; do not fabricate a provider recommendation.

## Shared evidence architecture

Activity Breakdown and Spike Guard must not independently scan the same
incremental reader. A second scan would consume no records or create cursor
ordering bugs.

Introduce one `LocalActivityEvidenceCoordinator` that owns the existing Claude
and Codex sources and performs one bounded scan after each successful usage
refresh when either feature is enabled. The batch gains transient session
evidence alongside aggregate activity segments.

The coordinator passes the same batch to:

- `ActivityAttributionCoordinator`, which consumes only category segments and
  persists aggregate attribution; and
- `SpikeGuardCoordinator`, which consumes quota samples plus transient session
  evidence and persists only aggregate event metadata.

When both features are off, sources reset and no transcript roots are scanned.
Disabling either feature does not disable the other. Deleting either feature's
history clears its own persisted aggregates. A full sensitive-data delete resets
the shared evidence cursors and both feature states.

## Persistence

`HistoryStore` adds an additive `spike_events` table containing only:

- opaque event UUID;
- provider, label, and reset timestamp;
- start, last-seen, and optional end timestamp;
- observed rate, baseline median, baseline p90, multiplier, and consumed percent;
- phase/severity;
- acknowledgement action and optional remind timestamp.

The table must have no project, path, session, activity excerpt, tool, prompt,
assistant, or transcript column. Project display names and launch-scoped session
keys are never passed to `HistoryStore`.

Events use the same 14-day retention as raw samples and activity attribution.
Turning Spike Guard off deletes all `spike_events` rows and resets detector
memory. A separate Clear Spike Guard History action is available while enabled.

## Settings and consent

The Activity settings pane adds:

```text
Adaptive Spike Guard
Warn when Claude or Codex uses quota much faster than your normal pace.
Project names are used only in memory to explain likely contributors.
```

The toggle defaults off. Enabling it:

- does not enable global alerts;
- does not enable Activity Breakdown, Context evidence, or Continuity;
- starts the shared evidence scan immediately;
- shows a notice when global notifications are disabled.

Disabling it deletes aggregate Spike Guard history and clears in-memory project,
session, detector, reminder, and silence state.

## Failure isolation

- Provider fetch failure: preserve normal stale-provider behavior; do not update
  or alert Spike Guard from a failed sample.
- Approximate window: no assessment or alert.
- History/database failure: publish unavailable, never interrupt usage refresh.
- Evidence source failure or byte-ceiling rejection: publish unavailable for the
  provider and suppress the alert.
- Activity classification ambiguity: contributor remains visible as
  Unclassified; it does not block provider-level anomaly detection.
- Clock moves backwards or interval is non-finite: discard the observation.
- App relaunch during an active event: restore aggregate dedupe/action state,
  but rebuild transient contributors from fresh local evidence.
- No safe alternative: recommend reducing parallel work without naming one.

No Spike Guard error may fail usage collection, forecasting, notifications,
Activity Breakdown, Context, Planner, subscriptions, or Continuity.

## Accessibility and presentation rules

- Every state is understandable without color.
- The card exposes one combined accessibility label containing provider, window,
  multiplier, impact, projection, confidence, and recommendation.
- Buttons have visible keyboard focus and descriptive labels.
- Expanded project rows use textual likelihood, not color alone.
- Animation is limited to a subtle state transition and is disabled under Reduce
  Motion.
- Numeric rates and percentages use monospaced digits.
- The existing QuotaBar palette, spacing, `DashboardCard`, and provider marks are
  reused; no new UI dependency is introduced.

## Diagnostics and documentation

Diagnostics may export only:

- Spike Guard enabled/disabled;
- detector state counts;
- last refresh success;
- aggregate active-event count.

Diagnostics must never include provider-window rates, project names, session
counts, session keys, paths, categories, event details, or acknowledgement
history.

Update README, privacy, trust, provider support, support, changelog, and package
description. Trust documentation must provide commands proving that project and
session fields do not exist in the SQLite schema or diagnostics output.

## Testing strategy

1. Pure baseline tests for reset isolation, phase buckets, minimum observation
   count, two-day requirement, median/p90, non-finite values, and time jumps.
2. Pure state-machine tests for brief bursts, sustained threshold, 3% impact,
   rearm hysteresis, reset, expected/remind/silence actions, and dedupe.
3. Evidence adapter tests for bounded project names, launch-scoped session keys,
   fresh-session emission, cursor generation changes, malformed `cwd`, and zero
   retention of full paths or raw content.
4. SQLite tests for migration, round trip, retention, clear-on-disable, and a
   schema privacy allowlist.
5. Coordinator tests proving one shared scan, independent consent, failure
   isolation, relaunch dedupe, and no project/session values passed to storage.
6. Notification tests for private wording, gating, reminders, silence, reset,
   and one alert per event.
7. Presentation and SwiftUI tests for every state, card ordering, expansion,
   actions, accessibility, keyboard focus, and reduced motion.
8. Fixture and UI tests for active spike, warming up, unavailable evidence, no
   alternative, and global alerts disabled.
9. Full unit, UI, Debug, and Release build gates plus live schema-only Claude and
   Codex validation without printing content.

## Acceptance criteria

1. A sustained Claude or Codex event that meets the baseline, multiplier,
   duration, impact, measured-window, and fresh-evidence gates produces exactly
   one private notification and one active in-app card.
2. A short burst, a sub-3% increase, an estimated window, insufficient history,
   stale evidence, or a failed scan never sends a spike notification.
3. The card explains observed rate, personal baseline, multiplier, impact,
   projection, likely session/project count, and recommendation.
4. Expanded inspection shows bounded transient project names but never exact
   per-project quota percentages.
5. Expected, Remind in 10m, Silence until reset, View provider, and Copy guidance
   behave as specified and remain isolated by provider/window/reset.
6. Project names, paths, session identifiers, prompts, assistant text, tool
   payloads, and transcript records are absent from SQLite and diagnostics.
7. Spike Guard and Activity Breakdown share one evidence scan and can be enabled
   or disabled independently.
8. Turning Spike Guard off deletes its aggregate events and clears its transient
   state without affecting Activity Breakdown or other features.
9. Existing QuotaBar behavior and verification suites remain green.

## Explicit non-goals

- stopping, pausing, killing, launching, or resuming CLI processes;
- automatically switching providers or sending a prompt;
- exact per-session or per-project quota allocation;
- prompt, response, thinking, command, or tool-payload display;
- cloud sync, telemetry, team monitoring, or remote alerts;
- Grok or Gemini Spike Guard support in the first release;
- user-defined quota budgets or custom statistical thresholds;
- long-term project productivity scoring.
