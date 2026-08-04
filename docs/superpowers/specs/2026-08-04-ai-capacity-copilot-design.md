# AI Capacity Copilot — design specification

Status: **for approval**. No production code until approved.

Baseline: `context-ledger` at `b70f4c2` (visual redesign complete). This document
was written after reading `AdvisorEngine`, `ForecastEngine`, `SubscriptionEngine`,
`AdvisorModels`, `UsageModels`, `HistoryStore`, `UsageCoordinator`,
`SettingsStore`, `OverviewPresentation`/`OverviewView`, `DashboardView`,
`DashboardPresentation`/`SubscriptionReportView`, `NotificationService`,
`UIFixture` and the existing test suites.

## 0. What this feature is, and is not

QuotaBar answers one question:

> Tell me what you need to accomplish, and I'll tell you which available
> provider is most likely to finish it, whether you should wait for a reset,
> and whether your subscriptions are earning their cost.

This is **capacity planning**. It is not a chatbot, a task manager, or a model
benchmark. Every recommendation is derived only from: reported quota, measured
usage history, measured burn rate, reset times, forecast state, user-entered
task duration, user-entered deadline, user-entered subscription prices,
completed-period utilisation, and provider availability.

**QuotaBar never claims one model is objectively better.** The word "best" may
only ever qualify a *time* ("Best after 12:15"), never a provider.

### 0.1 Findings from the codebase that shape this design

1. **Provider management has not landed.** The only per-provider switch is
   `SettingsStore.alertsEnabled(for:)`, which gates *notifications* and nothing
   else. `NotificationPlanning.plan` already accepts `enabledProviders:` for
   that purpose. There is no concept of a disabled provider elsewhere.

   *Consequence:* every new engine takes provider availability as an **input**
   — an ordered `[UsageSnapshot]` — and never enumerates `ProviderID.allCases`
   internally. When provider management does land, the change is at the call
   site only. Alert enablement is deliberately **not** reused as a planning
   filter: silencing Claude's notifications must not remove Claude from a plan.

2. **The forecasting system already exists and must not be duplicated.**
   `AdvisorEngine` produces measured per-provider/per-window rates
   (`AdvisorSummary.rates`), a general fallback rate (`overallRate`), capacity
   in hours (`capacity(window:rate:)`), and learned task sizes.
   `ForecastEngine` produces `UsageForecast` including `state`, `resetIn`,
   `leadTime` and `sparePercent`. The planner consumes these; it introduces no
   second notion of "rate" or "capacity".

3. **Retention is 14 days for raw samples** (`HistoryStore.retention`) and
   indefinite for completed-period peaks (`SubscriptionEngine.periodCap = 60`).
   Nothing in this feature extends either. See §6.

4. **`SubscriptionEngine.minimumPeriods = 2`** already gates every verdict, so
   the confidence ladder in §5 is aligned to it rather than invented.

## 1. Domain: Task Planner

New files:

```
QuotaBar/Domain/TaskPlannerModels.swift
QuotaBar/Advisor/TaskPlannerEngine.swift
QuotaBarTests/Advisor/TaskPlannerEngineTests.swift
```

### 1.1 Request

```swift
struct TaskPlanRequest: Equatable, Sendable {
    let duration: TimeInterval
    let deadline: Date?
    let preferredProvider: ProviderID?
    let parallelSessions: Int
    let start: TaskPlanStart
}

enum TaskPlanStart: Equatable, Sendable {
    case now
    case afterNextReset          // resolved against the candidate provider
    case at(Date)
}
```

`start` is part of the request because §3 makes the planner the what-if
simulator; a start time is a scenario input, not a separate feature.

### 1.2 Validation

```swift
enum TaskPlanRequestError: Equatable, Sendable {
    case durationNotPositive
    case durationTooLong          // > 24h
    case deadlineInPast           // deadline <= now
    case deadlineBeforeStart      // deadline <= resolved start
    case parallelSessionsOutOfRange   // outside 1...4
    case startTooFarAhead         // custom start > now + 24h
    case noProvidersAvailable
}
```

Constants live in one place and are boundary-tested:

```swift
enum TaskPlanLimits {
    static let maximumDuration: TimeInterval = 24 * 3600
    static let maximumStartOffset: TimeInterval = 24 * 3600
    static let parallelSessions = 1...4
    /// Finishing with less than this much quota left is "tight".
    static let tightRemainingPercent: Double = 15
    /// …as is finishing with less than this much further working time.
    static let tightBufferMinutes: Double = 30
    /// A reset must land inside this horizon to be offered as "start later".
    static let waitHorizon: TimeInterval = 24 * 3600
}
```

Validation is total: `TaskPlannerEngine.validate(_:now:available:)` returns
`[TaskPlanRequestError]` (possibly empty) and the engine refuses to plan while
any error stands. A preferred provider that is unavailable is **not** an error —
it is silently ignored and disclosed in the plan (§1.6), because the user's
preference should not block a useful answer.

### 1.3 Per-provider result

```swift
enum TaskFitVerdict: Equatable, Sendable { case fits, tight, doesNotFit, unknown }

enum TaskFitReason: Equatable, Sendable {
    case exhaustsBeforeFinish(shortfallSeconds: TimeInterval)
    case exhaustsBeforeReset
    case missesDeadline(bySeconds: TimeInterval)
    case rateNotMeasured
    case quotaApproximate
    case noUsableUsage
}

enum RateProvenance: Equatable, Sendable {
    case measured     // this provider/window has its own learned rate
    case estimated    // the user's general rate stood in
    case unknown      // no rate at all
}

struct ProviderTaskResult: Equatable, Identifiable, Sendable {
    let provider: ProviderID
    let verdict: TaskFitVerdict
    let expectedFinish: Date
    let requestedDuration: TimeInterval
    let usableCapacityHours: Double?      // tightest window, at the simulated rate
    let expectedRemainingPercent: Double? // of the limiting window, at finish
    let limitingWindowLabel: String?
    let crossesReset: Bool
    let rateProvenance: RateProvenance
    let quotaApproximate: Bool
    let isStale: Bool
    let reason: TaskFitReason?
    let explanation: String
    let bufferSeconds: TimeInterval?      // further working time left at finish
    let suggestedStart: Date?             // "best after" for this provider
    var id: ProviderID { provider }
}
```

Every field the UI needs is present; no view recomputes anything.

### 1.4 Simulation, window by window

For provider *P*, window *W*, resolved start *S*, task hours *T*, parallel *N*:

1. **Rate.** `measured = advisor.rates[P]?.rate(for: W.label)`. If non-nil,
   provenance `.measured`. Otherwise `fallback = AdvisorEngine().overallRate(advisor.rates)`;
   if non-nil, provenance `.estimated`. Otherwise provenance `.unknown` and the
   window contributes `.unknown`.
2. **Simulated rate** `r = rate × N`. A rate of 0 (or below) is treated as
   `.unknown` rather than infinite capacity — a provider that has never moved
   cannot be shown as able to absorb anything.
3. **Reset position.** `R = W.resetsAt`. The reset is *inside* the task when
   `R != nil && S < R < S + T`.
4. **No reset inside the task:**
   ```
   projected = W.usedPercent + r × T
   ```
   `fits` when `projected <= 100`; otherwise `doesNotFit` with
   `.exhaustsBeforeFinish`, where the shortfall is the seconds between running
   dry and the finish time.
5. **One reset inside the task:**
   ```
   hoursBeforeReset = (R − S) / 3600
   atReset          = W.usedPercent + r × hoursBeforeReset
   ```
   If `atReset > 100` → `doesNotFit` with `.exhaustsBeforeReset`.
   Otherwise usage after the reset is treated as **zero** and
   ```
   projected = r × (T − hoursBeforeReset)
   ```
   `crossesReset = true` and the result is disclosed as projected (§1.7).
6. **No second reset is ever simulated.** If `projected > 100` in step 5 the
   verdict is `doesNotFit`; the engine does not assume another refill whose
   timing it cannot know. This is the "do not simulate beyond another unknown
   reset boundary" rule.
7. **Remaining and buffer.**
   ```
   remaining      = 100 − projected
   bufferSeconds  = (remaining / r) × 3600
   ```
8. **Tight** when the window fits and either
   `remaining < TaskPlanLimits.tightRemainingPercent` **or**
   `bufferSeconds < TaskPlanLimits.tightBufferMinutes × 60`.

### 1.5 Combining windows into a provider verdict

Every window of the provider is evaluated. Then, in order:

1. any window `.unknown` → provider `.unknown` (an unknown window makes the
   whole answer unknown, never "ready" — mirrors `AdvisorEngine.readiness`);
2. any window `.doesNotFit` → provider `.doesNotFit`;
3. any window `.tight` → provider `.tight`;
4. otherwise `.fits`.

The **limiting window** is the authoritative window with the smallest
`remaining`; for an `.unknown` provider it is the first unknown window. Provider
`usableCapacityHours` is the limiting window's capacity at the simulated rate,
i.e. `AdvisorEngine.capacity(window:rate:)` divided by `N`.

A provider whose snapshot lacks `hasUsableUsage` yields `.unknown` with
`.noUsableUsage` and **no percentage at all** — never 0%.

`isStale` is `snapshot.status == .stale`, disclosed in the row.

A provider with any approximate window carries `quotaApproximate = true`. It may
appear as an alternative, always disclosed, and can never be the definitive
recommendation (§1.6).

### 1.6 Deadline, waiting, ranking

**Deadline.** `expectedFinish = S + duration`. If a deadline is supplied and
`expectedFinish > deadline`, the verdict becomes `.doesNotFit` with
`.missesDeadline`, whatever the quota says. Quota is not the only way to fail.

**Wait-for-reset.** For a provider that is not `.fits`, the engine re-simulates
from each of its window resets that fall within `waitHorizon`, earliest first.
The first such start that yields `.fits` becomes `suggestedStart`, but only when
either there is no deadline, or `start + duration <= deadline`. Waiting is never
suggested when waiting would miss the deadline.

**Ranking classes** (lower sorts first):

| Class | Contents |
|---|---|
| 0 `trustworthyFits` | `.fits`, `.measured`, not approximate |
| 1 `trustworthyTight` | `.tight`, `.measured`, not approximate |
| 2 `estimatedFits` | `.fits`/`.tight` that are `.estimated` or approximate |
| 3 `unknown` | `.unknown` |
| 4 `doesNotFit` | `.doesNotFit` |

Within a class, in order: greater `expectedRemainingPercent` first; then
`crossesReset == false` first (fewer reset-boundary assumptions); then the
preferred provider; then the position of the provider in the supplied snapshot
order (stable display order). Ranking never consults anything resembling model
quality.

**Recommendation.** `recommended` is the first result in class 0 or 1 — that is,
measured and not approximate. If none exists there is **no recommendation**;
alternatives are still ranked and shown. `fallback` is the next distinct usable
result after the recommendation.

### 1.7 Plan

```swift
struct TaskPlan: Equatable, Sendable {
    let request: TaskPlanRequest
    let resolvedStart: Date
    let generatedAt: Date
    let errors: [TaskPlanRequestError]
    let recommended: ProviderTaskResult?
    let alternatives: [ProviderTaskResult]   // ranked, excludes `recommended`
    let fallback: ProviderTaskResult?
    let waitSuggestion: WaitSuggestion?
    let isLearning: Bool                     // advisor has no taskSizes yet
    let evidenceNote: String?                // exact disclosure, see below
    let assumptions: [String]                // scenario assumptions, verbatim
}

struct WaitSuggestion: Equatable, Sendable {
    let provider: ProviderID
    let start: Date
    let additionalCapacityHours: Double?
}
```

`evidenceNote` is the single sentence that states how much of this answer is
measured, e.g. `"Rates for Claude and Codex are measured; Grok uses your
general pace."`. `assumptions` carries one line per non-obvious modelling
choice actually used in this plan, e.g. `"Assumes usage returns to 0% at
Claude's 12:15 reset."` and `"Assumes 2 sessions running at your measured
pace."`. Nothing is listed that did not apply.

### 1.8 Copy (exact, deterministic)

| Situation | Sentence |
|---|---|
| Fits | `Codex should finish this task with approximately 34% remaining.` |
| Tight | `Codex should finish this task, but with only about 9% to spare.` |
| Exhausts | `Claude is projected to run out about 42 minutes before completion.` |
| Misses deadline | `Codex would finish about 25 minutes after your deadline.` |
| Reset helps | `Claude resets at 12:15. Starting after the reset gives approximately 3h more usable capacity.` |
| Crosses reset | `This plan assumes Claude's 12:15 reset happens as scheduled.` |
| Estimated rate | `Grok may fit, but its rate is estimated from your other providers.` |
| Approximate quota | `Gemini's usage is inferred, so QuotaBar cannot confirm that this task will fit.` |
| No rate at all | `QuotaBar has not measured Grok's pace yet.` |
| Learning | `QuotaBar is still learning your working pace.` |
| Stale | `Claude's figures are 12m old.` |
| Nothing fits | `No available provider is projected to finish this task.` |

Banned everywhere: "guaranteed", "best model", "will definitely finish",
"optimal model", any comparative about model quality. Durations reuse
`UsageCoordinator.shortDuration`; percentages reuse
`Statistics.roundHalfToEven`; clock times use a local-time formatter.

## 2. Task Planner UX

`DashboardSelection` gains `.planner`, placed in the rail directly under
`Overview` (it is a *doing* destination, not an insight). Rail glyph: a
`◷`-style tile in the existing 20×20 `white @ 0.08` treatment, matching
Subscriptions and Context. No other rail change; the approved visual system is
untouched.

Files:

```
QuotaBar/Features/Planner/TaskPlannerPresentation.swift
QuotaBar/Features/Planner/TaskPlannerView.swift
QuotaBar/Features/Planner/ScenarioBar.swift
QuotaBarTests/Features/TaskPlannerPresentationTests.swift
QuotaBarTests/Features/TaskPlannerViewTests.swift
```

### 2.1 Input

- **Duration presets** from learned `advisor.taskSizes`: Quick fix / Feature /
  Long run. When `taskSizes == nil` the same three names are shown with
  disclosed fallbacks — **30 minutes / 2 hours / 4 hours** — under the line
  `Typical durations, until QuotaBar has learned yours.` The fallback is never
  presented as learned.
- **Custom duration**: stepper in 15-minute increments, 15m…24h.
- **Deadline**: optional; a toggle plus a `DatePicker` limited to `now…now+7d`.
- **Preferred provider**: optional menu of available providers.
- **Parallel sessions**: stepper 1…4, labelled `Sessions running at once`.
- **Start**: segmented `Now` / `After next reset` / `Custom`, the last opening a
  `DatePicker` bounded to `now…now+24h`.
- **`Check this task`** primary action; recomputation is local and synchronous.

### 2.2 Results

- Large recommended-provider card: mark, name, verdict chip, expected finish
  time, capacity remaining, limiting-window sentence, and the reset opportunity
  when one exists.
- Fallback provider line.
- Ordered comparison rows for every usable provider: mark, name, verdict chip,
  `ScenarioBar`, remaining %, limiting window, and disclosure chips for
  estimated / approximate / stale.
- `Reset scenario` button restoring defaults.

### 2.3 States

Empty (no input yet) · learning · invalid input (per-field messages) ·
no provider available · no provider fits · deadline impossible · loading
(recompute is synchronous, so this is only the first-refresh case) · hover ·
keyboard focus · reduced motion · VoiceOver.

### 2.4 Accessibility

Every result row is one `accessibilityElement(children: .ignore)` whose label
names, in order: provider, verdict, requested duration, expected finish,
remaining capacity, evidence confidence, limiting window. Example:

> `Codex, fits, 2 hours, finishes 11:40, about 34% remaining, measured, limited by the 5-hour window.`

The recommendation card additionally carries `.isHeader` on its title. Verdict
is never conveyed by colour alone: each chip carries its word. Controls are
real SwiftUI controls (`Stepper`, `DatePicker`, `Picker`, `Button`) so keyboard
and VoiceOver behaviour is inherited rather than reimplemented.

### 2.5 No task text is stored

The planner takes a duration, not a description. Nothing the user types about
*what* the task is exists in this release, so nothing is persisted, logged or
exported. Scenario inputs live in view state only.

## 3. What-if simulation

The planner **is** the simulator: changing duration, deadline, preferred
provider, parallel sessions or start recomputes immediately and locally.

The simulation is pure. It reads `snapshots`, `forecasts` and `advisor` and
writes nothing — no history rows, no settings, no forecast mutation. This is
enforced by the engine being a `struct` with no stored references and by tests
asserting the inputs are unchanged after planning.

### 3.1 `ScenarioBar` — visually distinct from the live forecast ghost

`CapacityBar`'s ghost means *observed forecast*. A hypothetical must not borrow
it. `ScenarioBar` therefore renders:

- track: `white @ 0.07`, radius 3 (same as `CapacityBar`);
- **current** usage: solid fill, zone colour at **0.55** opacity;
- **projected** extension: zone colour at 0.18 fill under a **1pt dashed**
  stroke (`dash: [3, 3]`) in the zone colour at 0.9 — dashes read as
  "not yet observed" and survive greyscale and colour-blind viewing;
- reset boundary, when the task crosses one: a 1pt vertical `Palette.accent`
  line at the boundary's position with a small `↻` glyph above it;
- threshold tick: identical to `CapacityBar` so the alert line stays in one
  visual language.

`ScenarioBar` is `accessibilityHidden`; its row states the numbers in words.
Under Reduce Motion no value transition animates; the bar redraws in place.

## 4. Today's AI Work Plan

Files:

```
QuotaBar/Domain/DailyPlanModels.swift
QuotaBar/Advisor/DailyPlanEngine.swift
QuotaBar/Features/Dashboard/TodayPlanPresentation.swift
QuotaBar/Features/Dashboard/TodayPlanCard.swift
QuotaBarTests/Advisor/DailyPlanEngineTests.swift
QuotaBarTests/Features/TodayPlanPresentationTests.swift
```

### 4.1 Goal persistence

```swift
struct DailyWorkGoal: Codable, Equatable, Sendable {
    let localDateKey: String     // "yyyy-MM-dd", local calendar
    let targetHours: Double      // clamped 0.5...16
}
```

Stored in `SettingsStore` under a new key `dailyWorkGoal`.

- Getter: decodes; if the stored `localDateKey` is not today's key, the stored
  goal is **ignored** and `nil` returned. The day rolls over without a write and
  without destroying yesterday's record.
- Setter: clamps `targetHours` to `0.5...16`, stamps today's key, publishes via
  `objectWillChange` (matching `alertThreshold`'s pattern) and writes.
- Absent or undecodable data yields `nil`, never a crash and never a zero goal.

**Effective target** = stored goal for today, else learned
`advisor.taskSizes?[.feature]` (the p50 of measured session durations — the
"median feature-session duration"), else **2 hours**. Which of the three was
used is carried in the output so the card can disclose it.

### 4.2 Engine

```swift
struct DailyPlanEngine: Sendable {
    func plan(targetHours: Double,
              snapshots: [UsageSnapshot],
              forecasts: [ProviderID: [UsageForecast]],
              advisor: AdvisorSummary,
              now: Date,
              calendar: Calendar) -> DailyPlan
}
```

Output:

```swift
struct DailyPlanAllocation: Equatable, Identifiable, Sendable {
    let provider: ProviderID
    let hours: Double
    let startsAfterReset: Date?    // when this block waits for a reset
    let provenance: RateProvenance
    let reason: String             // why this provider, in one clause
    var id: ProviderID { provider }
}

struct DailyPlan: Equatable, Sendable {
    let targetHours: Double
    let targetSource: DailyGoalSource      // .user, .learned, .fallback
    let recommendedNow: ProviderID?
    let allocations: [DailyPlanAllocation]
    let coveredHours: Double
    let unmetHours: Double
    let estimatedOnlyHours: Double         // shown separately, never summed in
    let upcomingResets: [DailyPlanReset]
    let atRiskProviders: [ProviderID]
    let isLearning: Bool
    let explanation: [String]
}
```

**Allocation rules**

1. Candidates are snapshots with `hasUsableUsage`.
2. A provider's capacity is its **tightest window's** capacity
   (`AdvisorEngine.providerCapacity`), never the sum of its windows — no
   double-counting.
3. **Confirmed** capacity comes only from providers that are neither approximate
   nor estimated. Estimated providers contribute to `estimatedOnlyHours` and are
   listed separately; approximate providers contribute to neither.
4. Allocation is capped by the hours remaining in the local day
   (`now` → end of local day), because a plan for today cannot spend tomorrow.
5. No allocation extends past an unknown future reset. Capacity is already
   quota-bounded and never includes a post-reset refill, so this holds by
   construction; a reset that lands *inside* the remaining day is surfaced in
   `upcomingResets` so the card can say "reserve it for later" rather than
   silently counting it.
6. Greedy by descending confirmed capacity, which minimises provider switches:
   the plan fills from one provider until its capacity or the target is
   exhausted before moving on.
7. A preferred provider (the current advisor recommendation) is placed first
   when its verdict is not at risk; otherwise the switch is made and `reason`
   explains it.
8. `unmetHours = max(0, target − coveredHours)`, stated honestly.
9. `atRiskProviders` are those with any `.unsafe` forecast.
10. The output is called an **allocation**, never a schedule: there is no
    calendar integration, and none is implied.

Example rendering:

> Use Codex for the next 2h. Claude resets at 12:15; reserve it for the
> remaining 3h. Approximately 1h of today's goal is not covered by currently
> measurable capacity.

### 4.3 Overview placement

`TodayPlanCard` is inserted into `OverviewView` **immediately below the
recommendation banner and above the provider grid**. It is compact: one
progress row (covered vs target), the recommended provider now, the next
meaningful reset, uncovered time when non-zero, and two buttons —
`Plan a task` (selects `.planner`) and `Adjust today's goal` (an inline stepper
popover writing `SettingsStore.dailyWorkGoal`). Detailed simulation stays on
the Planner.

States: learning · no providers · fully covered · partially covered ·
goal unset (uses the disclosed default).

### 4.4 Menu bar

No popover redesign. The approved 364pt popover gains **nothing** in this
release: a "Best now" line would duplicate the advisor card already at the top
of the popover, which already names the recommended provider. Listed as
future work rather than crowding an approved layout.

## 5. Subscription Value Coach

Files:

```
QuotaBar/Domain/SubscriptionValueModels.swift
QuotaBar/Advisor/SubscriptionValueEngine.swift
QuotaBar/Features/Dashboard/SubscriptionValuePresentation.swift
QuotaBarTests/Advisor/SubscriptionValueEngineTests.swift
QuotaBarTests/Features/SubscriptionValuePresentationTests.swift
```

`SubscriptionEngine` is **not** replaced. The coach consumes its
`SubscriptionRow` output plus the raw `PeriodTracker` evidence.

### 5.1 Confidence

```swift
enum EvidenceConfidence: Equatable, Sendable { case learning, low, medium, high }
```

| Completed periods | Confidence |
|---|---|
| 0–1 | `.learning` |
| 2–3 | `.low` |
| 4–7 | `.medium` |
| 8+ | `.high` |

**Validated against existing semantics:** `SubscriptionEngine.verdict` returns
`.unknown` below `minimumPeriods = 2`, so `.learning` covers exactly the range
in which no verdict exists. The boundaries are therefore aligned, not invented,
and `periodCap = 60` means `.high` is reachable in practice.

**Approximate evidence caps confidence at `.low`.** Whether a provider's
evidence is approximate is passed in as `approximateProviders: Set<ProviderID>`,
derived by the caller from live snapshots (`UsageSnapshot.isApproximate`) rather
than sniffed from the `~`-prefixed label, so the fact comes from data rather
than a string convention.

### 5.2 Assessment

```swift
enum ValueAction: Equatable, Sendable {
    case keep, review, considerCancelling, needsData
}

struct SubscriptionValueAssessment: Equatable, Identifiable, Sendable {
    let provider: ProviderID
    let verdict: SubscriptionVerdict
    let confidence: EvidenceConfidence
    let completedPeriods: Int
    let averageUtilisation: Double?
    let peakUtilisation: Double?
    let lowUsageStreak: Int
    let planName: String?
    let monthlyCost: Decimal?
    let currency: String?
    let renewalDate: Date?
    let monthlyRecoverable: Decimal?      // .cancel only
    let potentialAnnualSaving: Decimal?   // .cancel only, == monthlyCost × 12
    let evidence: [String]
    let action: ValueAction
    let limitation: String?
    var id: ProviderID { provider }
}
```

Verdict → action: `.keep`/`.upgrade` → `.keep`; `.downgrade` → `.review`;
`.cancel` → `.considerCancelling`; `.unknown` → `.needsData`. `.upgrade` maps to
`.keep` because recommending an upgrade would require the price of a larger
plan, which QuotaBar does not have and will not guess; the evidence line states
the ceiling instead.

### 5.3 Rules

- **Never** `.considerCancelling` below `SubscriptionEngine.minimumPeriods`.
  This is asserted directly against the constant, not a copy of its value.
- Only `.cancel` states money. `monthlyRecoverable` is the user-entered
  `monthlyCost`; `potentialAnnualSaving = monthlyCost × 12`, always labelled
  **potential**.
- `.downgrade` never invents a cheaper plan's price and carries no figure.
- No configured price → no money anywhere in that row.
- Currencies are never summed. The summary totals only aggregate when every
  contributing row shares one effective currency, reusing the existing
  single-currency guard already proven in `SubscriptionReportPresentation`;
  otherwise the total is `nil` and the card says so.
- No automatic cancellation, no cancellation URL, no claim about a provider's
  cancellation terms, no price fetching.

**Low-usage streak.** Walk `PeriodTracker.done` newest-first (it is appended
chronologically, so reversed). Count consecutive periods whose `peak` is below
`SubscriptionEngine.cancelPercent` (10). Stop at the first period at or above
it. The streak is evidence shown to the user; it does not by itself change the
verdict, which remains `SubscriptionEngine`'s.

### 5.4 Renewal date

`SubscriptionPlan` gains `renewalDate: Date?` with coding key `renewal_date`.
Swift's synthesised `Codable` decodes an absent optional as `nil`, so old
records load unchanged; a legacy-decoding test pins this. The memberwise
initialiser gains the parameter with a `nil` default so existing call sites
compile untouched.

- Editable in the existing Settings → Providers pane, beside plan and price.
- Never inferred, never assumed recurring.
- `renews in 12d` shown only when the date is configured **and** in the future.
  A past date shows nothing rather than a negative countdown.

### 5.5 UI

Added to `SubscriptionReportView` above the existing table, which is unchanged:

- **Summary card**: total monthly configured cost; confidently recoverable
  monthly amount (cancellations at `.medium` or `.high` only); potential annual
  saving; count of subscriptions still learning.
- **Per-provider coaching row**: action chip (`KEEP` / `REVIEW` /
  `CONSIDER CANCELLING` / `NEEDS DATA`), confidence chip, one or two evidence
  clauses, renewal countdown when configured, savings only when truthful.
- **`Why?`** disclosure expanding to the exact periods counted, the observed
  peak and average, the streak, and the thresholds used — the numbers behind
  the verdict, so the advice is checkable.
- **Edit plan** shortcut opening Settings via the existing `SettingsOpener`.

Language: "Consider cancelling", "Review before renewal", "Usage supports
keeping this plan", "Not enough evidence yet". Never "You must cancel",
"Guaranteed saving", "waste", or "unused" without an evidence clause beside it.

## 6. Persistence and history boundaries

No change to raw-sample retention (14 days), no new transcript or session-log
access, no new file reads. The only new persisted value is `DailyWorkGoal`
(§4.1).

**Cost-per-active-day and cost-per-session are deliberately not implemented.**
Honest per-day cost needs active-day counts across a whole billing period, but
raw samples expire at 14 days while periods can be a month. The retained
evidence cannot support the figure for the period it would be labelled with, so
it is listed as future work rather than fabricated.

New settings publish immediately, default safely, decode old data, and are
covered by round-trip and legacy tests. No destructive migration exists in this
feature.

## 7. Notifications

Unchanged. No new notification, no morning brief. Existing promises hold: at
most one per provider per reset, never on approximate data, per-provider and
forecast controls, global control. A future opt-in daily brief is noted in
documentation only.

## 8. Fixtures

`UIFixture` gains deterministic cases, each pure canned data touching no real
credentials, CLIs, history or user files:

`plannerReady` · `plannerLearning` · `noProviderFits` · `resetMakesTaskFit` ·
`approximateOnly` · `goalPartiallyCovered` · `strongCancellation` ·
`subscriptionLearning` · `noPrices` · `mixedCurrencies`.

Cases needing period or plan evidence seed them through the existing
`SettingsStore` fixture suite (already isolated per fixture by
`AppEnvironment.forCurrentLaunch`), not by touching real defaults.

## 9. Tests

Every bullet the brief lists is covered, plus: purity (planner mutates no
input), determinism (same inputs → identical plan), the exact tie-break order,
`DailyWorkGoal` clamping and rollover, `SubscriptionPlan` legacy decoding, and
the exact accessibility strings. Existing tests are not weakened; the four
protected suites (`ContextSafetyTests`, `SessionEvidenceTests`,
`MarkdownDocumentTests`, `ProviderParserTests`) are untouched.

## 10. Commit sequence

As specified in the brief: (1) spec + plan, (2) planner domain, (3) planner UI,
(4) daily-plan engine + persistence, (5) Today Plan Overview UI, (6) value-coach
domain, (7) value-coach UI, (8) verification and documentation. Strict TDD, one
commit per stage, the full `QuotaBarTests` command green before each.

## 11. Self-review

Checked for placeholders, contradictions, unsupported claims and missing states.

**Resolved during review**

1. *Contradiction — "enabled providers".* The brief says plan only across
   enabled providers if provider management has landed. It has not; only alert
   toggles exist. Reusing alert enablement as a planning filter would silently
   remove a provider from plans because its notifications were silenced.
   Resolved: availability is an input (`[UsageSnapshot]`), alert settings are
   not consulted by any planning engine. §0.1.
2. *Unsupported claim — approximate evidence.* Detecting approximate billing
   evidence from a `~`-prefixed label is a string convention, not data.
   Resolved: `approximateProviders` is passed in from live snapshots. §5.1.
3. *Missing state — rate of zero.* A provider that has never moved would have
   `capacity = ∞` under `(100 − used)/rate`. Resolved: a non-positive rate is
   `.unknown`, not infinite capacity. §1.4 step 2.
4. *Missing state — unavailable preferred provider.* Treating it as a
   validation error would block a useful answer. Resolved: ignored and
   disclosed. §1.2.
5. *Missing state — deadline before a custom start.* Added
   `.deadlineBeforeStart`, distinct from `.deadlineInPast`. §1.2.
6. *Overreach — cost-per-active-day.* Retained evidence cannot support it
   honestly. Resolved: future work, with the reason stated. §6.
7. *Overreach — menu-bar "Best now".* Would duplicate the advisor card already
   at the top of the popover and crowd an approved layout. Resolved: not in
   this release. §4.4.
8. *Ambiguity — `.upgrade` action.* Recommending an upgrade needs a price
   QuotaBar does not have. Resolved: maps to `.keep`, evidence states the
   ceiling. §5.2.
9. *Ambiguity — "second reset".* Clarified that exceeding quota after one
   simulated reset is `doesNotFit`; no further refill is assumed. §1.4 step 6.
10. *Visual honesty — ghost reuse.* A hypothetical drawn with the live
    forecast ghost would imply observation. Resolved: `ScenarioBar` uses a
    dashed projection that survives greyscale. §3.1.

**Known limitations, stated rather than hidden**

- Capacity assumes the measured rate holds for the whole task; a task that is
  unusually heavy will burn faster than the plan says. Disclosed as an
  assumption rather than modelled.
- Only one reset per window is ever simulated.
- Fallback preset durations are not learned and are labelled as such.
- The daily plan is an allocation, not a schedule; there is no calendar.
- Confidence is a function of completed-period count alone; it does not model
  variance across periods.
