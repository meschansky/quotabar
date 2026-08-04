# AI Capacity Copilot — implementation plan

Design: `docs/superpowers/specs/2026-08-04-ai-capacity-copilot-design.md` (approved).
Baseline: `context-ledger` at `b70f4c2`.

Strict TDD throughout: a focused RED gate first, then implementation, then the
full green gate. One commit per stage. Never batch stages, never proceed while
anything is failing or disabled.

## Gate command, run after every stage

```bash
cd NativeApp
xcodegen generate                    # only when files were added or removed
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' -only-testing:QuotaBarTests CODE_SIGNING_ALLOWED=NO
```

Note for this machine: xcodebuild emits many non-fatal
`com.apple.linkd.autoShortcut` lines containing the substring `error:`. Filter
on `\.swift:[0-9]+:[0-9]+: error:` or real results are masked. New test files
are invisible until `xcodegen generate` has run.

## Before every commit

`git status --short` · `git var GIT_AUTHOR_IDENT` (expect
`bbastia <biswajitbastia2@gmail.com>`; remote is `github.com/bbastia/quotabar`,
so the personal identity is correct) · stage only that stage's files ·
`git diff --cached --check` · no AI attribution or `Co-Authored-By` trailer.

**Never stage or discard** the pre-existing working-tree files:
`NativeApp/.DS_Store`, `README.md`, `docs/privacy.md`, `docs/trust.md`,
`website/index.html`, `NativeApp/QuotaBarTests/Context/DocumentationTests.swift`,
`docs/superpowers/specs/2026-08-03-quotabar-redesign-handoff.md`,
`docs/superpowers/specs/redesign-prototype/`. No `reset`, `restore`,
`checkout`, `clean` or `rebase` at any point.

---

## Commit 1 — design and implementation plan

Files: the approved spec and this plan. No production code.

---

## Commit 2 — Task Planner pure domain

**RED** `QuotaBarTests/Advisor/TaskPlannerEngineTests.swift`

Validation: zero duration · negative duration · duration > 24h · deadline in the
past · deadline before a custom start · parallel sessions 0 and 5 · custom start
beyond 24h · no providers available. Boundaries pass at exactly 24h, exactly 1
and exactly 4 sessions.

Simulation: one provider fits · tight at exactly 15% remaining · tight at
exactly 30 minutes of buffer · not tight at 15.1% / 30.1min · exhausts before
finish · exhausts before reset · fits because a reset lands safely mid-task ·
no second reset is assumed · parallel sessions change the projection ·
every window must fit · one unknown window makes the provider unknown ·
zero rate is unknown, not infinite · estimated fallback rate is disclosed ·
approximate provider never becomes the recommendation · stale disclosed ·
provider absent from the snapshot list is excluded · no usable usage yields no
percentage.

Waiting: waiting improves fit → `suggestedStart` · waiting would miss the
deadline → no suggestion · reset outside the 24h horizon → no suggestion.

Ranking: the five classes in order · each tie-break in turn (remaining, then
reset assumptions, then preferred, then supplied order) · deterministic across
repeated calls · preferred provider honoured only when safe · unavailable
preferred provider ignored and disclosed · no provider fits.

Purity: inputs unchanged after planning; two identical calls produce equal plans.

Copy: each sentence in the design's table, verbatim; the banned-word list absent.

**GREEN** `QuotaBar/Domain/TaskPlannerModels.swift`,
`QuotaBar/Advisor/TaskPlannerEngine.swift`. No UI, no wiring.

---

## Commit 3 — Planner presentation and What-if UI

**RED** `QuotaBarTests/Features/TaskPlannerPresentationTests.swift` (exact copy,
verdict chips, disclosure chips, fallback-preset disclosure, accessibility
strings, empty/learning/invalid/no-fit/deadline-impossible states) and
`QuotaBarTests/Features/TaskPlannerViewTests.swift` (offscreen render per state,
routing callbacks, `Reset scenario`).

**GREEN** `QuotaBar/Features/Planner/TaskPlannerPresentation.swift`,
`TaskPlannerView.swift`, `ScenarioBar.swift`; `DashboardSelection.planner`;
rail entry under Overview; `DashboardView` routing; `DashboardRoot` passes
snapshots, forecasts, advisor and `now`.

Note: `ImageRenderer` draws `ScrollView` content as an empty rectangle, so
render tests prove layout does not trap, not pixels. Anything asserted about
appearance is asserted on the presentation model.

---

## Commit 4 — Daily Plan engine and persistence

**RED** `QuotaBarTests/Advisor/DailyPlanEngineTests.swift` and additions to
`QuotaBarTests/Persistence/SettingsStoreTests.swift` /
`SettingsStoreObservationTests.swift`.

Goal: clamp below 0.5 and above 16 · today's key round-trips · yesterday's key
is ignored without being destroyed · absent and corrupt data yield nil ·
writing publishes `objectWillChange`.

Engine: default from learned feature duration · 2h fallback · user goal wins ·
`targetSource` reported · allocation uses the tightest window · no
double-counting across a provider's windows · approximate excluded from
confirmed · estimated reported separately and never summed in · capped by hours
left in the local day · reset ordering · minimal switching · partial uncovered
goal · no providers · learning state · at-risk providers.

**GREEN** `QuotaBar/Domain/DailyPlanModels.swift`,
`QuotaBar/Advisor/DailyPlanEngine.swift`, `SettingsStore.dailyWorkGoal`.

---

## Commit 5 — Today Plan Overview UI

**RED** `QuotaBarTests/Features/TodayPlanPresentationTests.swift`: exact copy for
covered / partially covered / uncovered / learning / no providers / default-goal
disclosure; accessibility label; the two button callbacks.

**GREEN** `TodayPlanPresentation.swift`, `TodayPlanCard.swift`, insertion into
`OverviewView` below the banner and above the provider grid, `Plan a task`
routing to `.planner`, goal stepper writing through `SettingsStore`. Fixture
cases `plannerReady`, `plannerLearning`, `goalPartiallyCovered`.

---

## Commit 6 — Subscription Value Coach domain

**RED** `QuotaBarTests/Advisor/SubscriptionValueEngineTests.swift`: confidence at
each boundary (1/2, 3/4, 7/8) · approximate evidence capped at `.low` ·
low-usage streak · streak ends at the first higher-use period · streak of zero ·
no cancellation below `SubscriptionEngine.minimumPeriods` (asserted against the
constant) · `.cancel` carries the user-entered saving · `.downgrade` carries no
figure · missing price carries no money anywhere · annual saving is
`monthlyCost × 12` · mixed currencies never aggregated · `.upgrade` maps to
`.keep` · renewal absent / past / future. Plus `SubscriptionPlan` legacy
decoding without `renewal_date`, and a full round trip with it.

**GREEN** `QuotaBar/Domain/SubscriptionValueModels.swift`,
`QuotaBar/Advisor/SubscriptionValueEngine.swift`, `SubscriptionPlan.renewalDate`
(defaulted parameter so existing call sites compile untouched).

---

## Commit 7 — Subscription Value Coach UI

**RED** `QuotaBarTests/Features/SubscriptionValuePresentationTests.swift`:
summary totals · single-currency guard · learning count · action and confidence
chips · evidence clauses · renewal countdown · `Why?` disclosure contents ·
accessibility. Settings renewal-date editing round-trips.

**GREEN** `SubscriptionValuePresentation.swift`, coach components above the
existing (unchanged) table in `SubscriptionReportView`, renewal-date editor in
Settings → Providers. Fixture cases `strongCancellation`,
`subscriptionLearning`, `noPrices`, `mixedCurrencies`, `noProviderFits`,
`resetMakesTaskFit`, `approximateOnly`.

---

## Commit 8 — Final verification and documentation

```bash
cd NativeApp
xcodegen generate
xcodebuild test  -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' -only-testing:QuotaBarTests CODE_SIGNING_ALLOWED=NO
xcodebuild build -project QuotaBar.xcodeproj -scheme QuotaBar \
  -configuration Release -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO
xcodebuild test  -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' -only-testing:QuotaBarUITests
```

Then a fixture launch for visual checks, and documentation. Screenshots only if
they can be separated safely from the user's uncommitted README work; if not,
skipped and reported rather than forced.

**Known environmental limit, to be reported honestly, never as a pass:** the
macOS UI-test runner cannot bootstrap here — it exits 65 with *"Early unexpected
exit … Test crashed with signal kill before establishing connection"* — because
the runner needs Accessibility permission from an interactive session. This
reproduces on UI test classes untouched by this work, so it is environmental.
Interactive checks that depend on it (VoiceOver, keyboard focus, Reduce Motion,
light-vs-dark menu bar) will be reported as unverified.

## Risks

1. **Scope.** Three engines and four surfaces. Mitigated by the commit split:
   each domain lands and goes green before its UI exists.
2. **Overreach into advice.** Every sentence is deterministic and drawn from the
   design's copy table; the banned-word list is asserted in tests.
3. **Double forecasting.** The planner reuses `AdvisorEngine` rates and
   `capacity`; no new rate maths is introduced.
4. **Approved visual system.** Additive only: one rail entry, one Overview card,
   one section above the subscriptions table. The popover is untouched.

---

## Outcome

All eight stages landed. Final gate: **605 tests executed, 5 skipped, 0
failures**, `** TEST SUCCEEDED **`; Release build for
`generic/platform=macOS` `** BUILD SUCCEEDED **` with zero Swift warnings.

### Deviations from the plan, and why

1. **The planner does not take `forecasts`.** The design listed it as an
   input, but the planner computes its own projection from measured rates and
   would never have read it. An unused parameter is a claim about what the
   code consults, so it was dropped rather than threaded through.
2. **A sixth ranking tie-break was added**: within a disclosed class, a
   measured quota outranks an inferred one. Grok-with-a-borrowed-rate now
   ranks above Gemini-with-an-inferred-quota, because borrowing a pace is a
   smaller leap than inferring the quota itself. Caught by a ranking test.
3. **`ProviderTaskResult` gained `currentPercent` and `resetAt`.** The
   scenario bar needs both to draw where the user stands and where the refill
   lands; deriving them in the view would have put planning arithmetic back
   into rendering.
4. **`proseDuration` moved to `UsageCoordinator`** from a private method on
   `NotificationPlanning`, so a notification body and a planner explanation
   phrase the same span identically.

### Defects the tests and the visual pass caught

- Starting after a future reset was simulated against today's spent quota, so
  "wait for the reset" could never turn a miss into a fit.
- A measured rate of zero made capacity infinite rather than unknown.
- `cardTitle` double-appended "WINDOW" to a spoken name that already ended in
  one.
- `shortDuration(0)` renders "0s"; on a card measured entirely in hours that
  had to be "0h".
- `ScenarioBar` painted the current span in the *projected* zone colour, so a
  40% bar heading for 88% read as already red. Current and projected now carry
  their own zone colours, which is the whole point of showing the crossing.

### Future work, deliberately not built

- Cost-per-active-day and cost-per-session: 14-day sample retention cannot
  honestly support a figure labelled with a month-long billing period.
- A menu-bar "Best now" line: it would duplicate the advisor card already at
  the top of the popover.
- An opt-in daily brief notification: this release adds no notifications.
