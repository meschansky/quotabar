# Adaptive Spike Guard Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Detect sustained abnormal Claude or Codex quota consumption, explain likely transient local contributors, and recommend a safe next action without storing project or session details.

**Architecture:** A pure baseline/statistical engine and a pure hysteretic state machine consume existing quota samples. One shared local-evidence coordinator scans the existing Claude/Codex adapters once and feeds both Activity Breakdown and Spike Guard; project/session evidence remains in memory. A main-actor Spike Guard coordinator persists only aggregate event metadata, publishes presentation state, and delegates private notification wording to a separate planner.

**Tech Stack:** Swift 6, SwiftUI, XCTest, SQLite through the existing `SQLiteDatabase`, UserNotifications through the existing `NotificationService`, XcodeGen, macOS 13+.

## Global Constraints

- Preserve every pre-existing dirty and untracked file; never reset, restore, clean, stash, or overwrite unrelated work.
- Do not stage or commit unless the user explicitly authorizes it. Every commit checkpoint below is conditional.
- Add no package or framework dependency.
- Adaptive Spike Guard is off by default and independent of Activity Breakdown, Context evidence, Continuity, and global alerts.
- Initial support is Claude and Codex only. Grok, Gemini, and every approximate window are non-alertable.
- Project display names, paths, session identifiers, prompts, responses, thinking, commands, tool inputs, tool outputs, and raw transcript records must never reach SQLite, UserDefaults, diagnostics, notifications, logs, or the clipboard.
- A project display name is transient, derived from only the final path component, stripped of control characters, and capped at 80 characters.
- Never assign a quota percentage to a project or session. Contributor wording must say `likely`, `possible`, or `may`.
- QuotaBar must never stop, pause, kill, launch, resume, or send work to a CLI.
- A Spike Guard failure must never fail usage refresh, forecasting, ordinary notifications, Activity Breakdown, Context, Planner, subscriptions, or Continuity.
- Reuse existing `Palette`, `DashboardCard`, provider marks, advisor disclosures, focus styling, and Reduce Motion behavior.
- Run `xcodegen generate` before Xcode verification because `NativeApp/project.yml` is authoritative.

---

### Task 1: Stable spike domain and personal-baseline engine

**Files:**
- Create: `NativeApp/QuotaBar/SpikeGuard/SpikeGuardModels.swift`
- Create: `NativeApp/QuotaBar/SpikeGuard/SpikeGuardBaselineEngine.swift`
- Create: `NativeApp/QuotaBarTests/SpikeGuard/SpikeGuardBaselineEngineTests.swift`

**Interfaces:**
- Consumes: `ActivitySample`, `UsageWindow`, `ProviderID`, `ForecastEngine.resetDrop`.
- Produces: `SpikeWindowKey`, `SpikeResetPhase`, `SpikeBaseline`,
  `SpikeObservation`,
  `SpikeGuardBaselineEngine.baseline(samples:provider:label:phase:excludingAfter:calendar:)`,
  and `SpikeGuardBaselineEngine.currentObservation(samples:key:now:)`.

- [ ] **Step 1: Add failing tests for reset phase and baseline eligibility**

```swift
import XCTest
@testable import QuotaBar

final class SpikeGuardBaselineEngineTests: XCTestCase {
    private let engine = SpikeGuardBaselineEngine()
    private let now = Date(timeIntervalSince1970: 2_000_000)

    func testFiveHourWindowUsesEarlyMiddleAndLateResetPhases() {
        XCTAssertEqual(engine.resetPhase(label: "5h",
                                         resetsAt: now.addingTimeInterval(4 * 3600),
                                         at: now), .early)
        XCTAssertEqual(engine.resetPhase(label: "5h",
                                         resetsAt: now.addingTimeInterval(2 * 3600),
                                         at: now), .middle)
        XCTAssertEqual(engine.resetPhase(label: "5h",
                                         resetsAt: now.addingTimeInterval(30 * 60),
                                         at: now), .late)
    }

    func testBaselineRequiresEightRatesAcrossTwoLocalDays() {
        let oneDay = samples(dayOffsets: [0], ratesPerDay: 8)
        XCTAssertNil(engine.baseline(samples: oneDay, provider: .claude,
                                     label: "5h", phase: .middle,
                                     excludingAfter: now, calendar: utc))

        let twoDays = samples(dayOffsets: [-1, 0], ratesPerDay: 4)
        let value = engine.baseline(samples: twoDays, provider: .claude,
                                    label: "5h", phase: .middle,
                                    excludingAfter: now, calendar: utc)
        XCTAssertEqual(value?.observationCount, 8)
        XCTAssertEqual(value?.activeDayCount, 2)
    }
}
```

Test helpers must create adjacent samples one to thirty minutes apart with the
same reset identity. Add cases for different providers, labels, reset periods,
reset drops, reset timestamp advances, zero/negative deltas, duplicate times,
backward clocks, NaN/infinity, and observations outside the requested phase.

- [ ] **Step 2: Run the focused test and verify RED**

Run:

```bash
cd NativeApp
xcodegen generate
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' \
  -only-testing:QuotaBarTests/SpikeGuardBaselineEngineTests \
  CODE_SIGNING_ALLOWED=NO
```

Expected: compilation fails because the Spike Guard types do not exist.

- [ ] **Step 3: Add the stable domain contracts**

```swift
import Foundation

struct SpikeWindowKey: Codable, Equatable, Hashable, Sendable {
    let provider: ProviderID
    let label: String
    let resetsAt: Date?
}

enum SpikeResetPhase: String, Codable, CaseIterable, Sendable {
    case early, middle, late
}

struct SpikeBaseline: Equatable, Sendable {
    let medianRate: Double
    let p90Rate: Double
    let observationCount: Int
    let activeDayCount: Int
    let phase: SpikeResetPhase
}

struct SpikeObservation: Equatable, Sendable {
    let startedAt: Date
    let endedAt: Date
    let rate: Double
    let consumedPercent: Double
    let sampleCount: Int
}

enum SpikeGuardLimits {
    static let historyRetention: TimeInterval = HistoryStore.retention
    static let minimumBaselineObservations = 8
    static let minimumBaselineDays = 2
    static let minimumInterval: TimeInterval = 60
    static let maximumInterval: TimeInterval = 30 * 60
    static let minimumCurrentSpan: TimeInterval = 5 * 60
    static let maximumCurrentSpan: TimeInterval = 30 * 60
    static let minimumCurrentSamples = 3
    static let minimumImpactPercent = 3.0
    static let multiplier = 2.5
    static let highNormalMultiplier = 1.25
    static let absoluteRateFloor = 0.5
    static let sustainDuration: TimeInterval = 5 * 60
    static let evidenceFreshness: TimeInterval = 10 * 60
    static let rearmMultiplier = 1.5
}
```

- [ ] **Step 4: Implement deterministic phase, rate, median, and p90 calculation**

`SpikeGuardBaselineEngine` must:

1. sort samples oldest-first;
2. compare only adjacent samples with matching provider, label, and reset;
3. reject intervals outside 60 seconds through 30 minutes;
4. reject non-finite values and non-positive deltas;
5. reject a drop greater than `ForecastEngine.resetDrop` or reset advance greater
   than `ForecastEngine.resetAdvance`;
6. bucket by time remaining divided by nominal duration;
7. use the existing `Statistics.median(_:)` and
   `Statistics.percentile(_:p:)` helpers so interpolation matches QuotaBar's
   Python golden fixtures;
8. exclude observations ending on or after `excludingAfter`;
9. require eight observations on at least two local date keys.

```swift
struct SpikeGuardBaselineEngine: Sendable {
    func resetPhase(label: String, resetsAt: Date, at timestamp: Date)
        -> SpikeResetPhase {
        let duration: TimeInterval = switch label {
        case "5h": 5 * 3600
        case "week", "opus": 7 * 86_400
        default: ForecastEngine.defaultLookback
        }
        let fraction = min(max(resetsAt.timeIntervalSince(timestamp) / duration, 0), 1)
        if fraction > 2.0 / 3.0 { return .early }
        if fraction > 1.0 / 3.0 { return .middle }
        return .late
    }

    func baseline(samples: [ActivitySample], provider: ProviderID, label: String,
                  phase: SpikeResetPhase, excludingAfter cutoff: Date,
                  calendar: Calendar = .current) -> SpikeBaseline? {
        let rates = rateObservations(samples: samples, provider: provider,
                                     label: label, phase: phase)
            .filter { $0.endedAt < cutoff }
        let days = Set(rates.map {
            SettingsStore.localDateKey($0.endedAt, calendar: calendar)
        })
        guard rates.count >= SpikeGuardLimits.minimumBaselineObservations,
              days.count >= SpikeGuardLimits.minimumBaselineDays else { return nil }
        let values = rates.map(\.rate).sorted()
        guard let median = Statistics.median(values),
              let p90 = Statistics.percentile(values, p: 90) else { return nil }
        return SpikeBaseline(medianRate: median,
                             p90Rate: p90,
                             observationCount: values.count,
                             activeDayCount: days.count,
                             phase: phase)
    }
}
```

Implement `currentObservation(samples:key:now:)` from the most recent active
reset period. It returns nil unless there are at least three samples spanning
five to thirty minutes and the finite positive delta is at least 3%.

- [ ] **Step 5: Run focused and full unit tests**

Run the focused command from Step 2, then:

```bash
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' -only-testing:QuotaBarTests \
  CODE_SIGNING_ALLOWED=NO
```

Expected: focused and full tests pass; `git diff --check` prints nothing.

- [ ] **Step 6: Conditional checkpoint**

If and only if the user has authorized commits, stage only the three Task 1
files and commit with `feat: add adaptive spike baseline`.

---

### Task 2: Pure sustained-spike state machine and recommendation policy

**Files:**
- Create: `NativeApp/QuotaBar/SpikeGuard/SpikeGuardEngine.swift`
- Create: `NativeApp/QuotaBarTests/SpikeGuard/SpikeGuardEngineTests.swift`

**Interfaces:**
- Consumes: Task 1 `SpikeBaseline` and `SpikeObservation`, current
  `UsageWindow`, evidence health/freshness, contributor counts, and
  `AdvisorSummary.ranked`.
- Produces: `SpikeGuardTracker`, `SpikeGuardAssessment`,
  `SpikeGuardEvaluationInput`, `SpikeGuardEvaluation`, and
  `SpikeGuardEngine.evaluate(input:tracker:)`.

- [ ] **Step 1: Add RED tests for burst rejection, sustained activation, and hysteresis**

```swift
final class SpikeGuardEngineTests: XCTestCase {
    private let engine = SpikeGuardEngine()
    private let now = Date(timeIntervalSince1970: 3_000_000)

    func testOneAbnormalEvaluationOnlyStartsWatching() {
        let result = engine.evaluate(input: input(now: now, multiplier: 3.0),
                                     tracker: nil)
        XCTAssertEqual(result.assessment.phase, .watching)
        XCTAssertFalse(result.shouldNotify)
    }

    func testSameSpikeAfterFiveMinutesBecomesActiveOnce() {
        let first = engine.evaluate(input: input(now: now, multiplier: 3.0),
                                    tracker: nil)
        let second = engine.evaluate(
            input: input(now: now.addingTimeInterval(301), multiplier: 3.2),
            tracker: first.tracker)
        XCTAssertEqual(second.assessment.phase, .active)
        XCTAssertTrue(second.shouldNotify)

        let third = engine.evaluate(
            input: input(now: now.addingTimeInterval(360), multiplier: 3.1),
            tracker: second.tracker)
        XCTAssertFalse(third.shouldNotify)
    }

    func testTwoBelowRearmEvaluationsCloseTheEvent() {
        let result = driveActiveEvent()
        let firstLow = engine.evaluate(input: input(now: now.addingTimeInterval(700),
                                                    multiplier: 1.4),
                                       tracker: result.tracker)
        XCTAssertEqual(firstLow.assessment.phase, .cooldown)
        let secondLow = engine.evaluate(input: input(now: now.addingTimeInterval(760),
                                                     multiplier: 1.3),
                                        tracker: firstLow.tracker)
        XCTAssertEqual(secondLow.assessment.phase, .normal)
    }
}
```

Add tests for a sub-3% event, missing baseline, unsupported provider, approximate
window, stale/failed evidence, reset change, backward time, non-finite values,
Expected, Remind in 10m, Silence until reset, no safe alternative, and
approximate alternatives.

- [ ] **Step 2: Run focused tests and verify RED**

```bash
cd NativeApp
xcodegen generate
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' \
  -only-testing:QuotaBarTests/SpikeGuardEngineTests \
  CODE_SIGNING_ALLOWED=NO
```

Expected: compilation fails for missing state-machine types.

- [ ] **Step 3: Add assessment and tracker contracts**

```swift
enum SpikeGuardPhase: String, Codable, Sendable {
    case disabled, warmingUp, normal, watching, active, cooldown, unavailable
}

enum SpikeGuardUserAction: String, Codable, Sendable {
    case none, expected, remind, silenceUntilReset
}

struct SpikeGuardRecommendation: Equatable, Sendable {
    let alternative: RankedProvider?
    let shouldReviewParallelWork: Bool
}

struct SpikeGuardAssessment: Equatable, Sendable {
    let key: SpikeWindowKey
    let phase: SpikeGuardPhase
    let observedRate: Double?
    let baselineMedianRate: Double?
    let baselineP90Rate: Double?
    let multiplier: Double?
    let consumedPercent: Double?
    let observedSpan: TimeInterval?
    let projectedPercentIn30Minutes: Double?
    let sessionCount: Int
    let projectCount: Int
    let dominantCategory: ActivityCategory?
    let recommendation: SpikeGuardRecommendation?
}

struct SpikeGuardEvaluationInput: Equatable, Sendable {
    let key: SpikeWindowKey
    let window: UsageWindow
    let baseline: SpikeBaseline?
    let observation: SpikeObservation?
    let evidenceSucceeded: Bool
    let evidenceIsFresh: Bool
    let sessionCount: Int
    let projectCount: Int
    let dominantCategory: ActivityCategory?
    let recommendation: SpikeGuardRecommendation?
    let now: Date
}

struct SpikeGuardTracker: Equatable, Sendable {
    let key: SpikeWindowKey
    var watchingSince: Date?
    var lastEvaluatedAt: Date
    var eventID: UUID?
    var didNotify = false
    var belowRearmCount = 0
    var action: SpikeGuardUserAction = .none
    var remindAt: Date?
}

struct SpikeGuardEvaluation: Equatable, Sendable {
    let assessment: SpikeGuardAssessment
    let tracker: SpikeGuardTracker?
    let shouldNotify: Bool
}
```

- [ ] **Step 4: Implement the deterministic policy**

Use this exact anomaly threshold:

```swift
let threshold = max(SpikeGuardLimits.multiplier * baseline.medianRate,
                    SpikeGuardLimits.highNormalMultiplier * baseline.p90Rate,
                    SpikeGuardLimits.absoluteRateFloor)
let multiplier = observation.rate / max(baseline.medianRate,
                                        SpikeGuardLimits.absoluteRateFloor)
let isAnomalous = observation.rate >= threshold
    && observation.consumedPercent >= SpikeGuardLimits.minimumImpactPercent
```

`evaluate` must return `.watching` on the first anomalous evaluation, `.active`
only after five elapsed minutes and a second anomalous evaluation, and
`shouldNotify == true` once per event. `.expected` suppresses until rearm/reset;
`.remind` permits one new notification at `remindAt` only while active;
`.silenceUntilReset` suppresses for the exact key. Two consecutive evaluations
below `1.5 * baseline.medianRate` close the event.

Recommendation selection is:

```swift
func recommendation(spiking provider: ProviderID,
                    ranked: [RankedProvider], sessionCount: Int,
                    enabled: Set<ProviderID>) -> SpikeGuardRecommendation {
    let alternative = ranked.first {
        $0.provider != provider && enabled.contains($0.provider)
            && !$0.approximate && $0.capacityHours > 0
    }
    return SpikeGuardRecommendation(alternative: alternative,
                                    shouldReviewParallelWork: sessionCount > 1)
}
```

- [ ] **Step 5: Run focused/full tests and lint the diff**

Run Task 2 focused tests, all `QuotaBarTests`, and `git diff --check`.

- [ ] **Step 6: Conditional checkpoint**

If authorized, commit only Task 2 files with `feat: detect sustained quota spikes`.

---

### Task 3: Aggregate-only Spike Guard persistence

**Files:**
- Create: `NativeApp/QuotaBar/SpikeGuard/SpikeGuardPersistenceModels.swift`
- Modify: `NativeApp/QuotaBar/Persistence/HistoryStore.swift`
- Modify: `NativeApp/QuotaBarTests/Persistence/HistoryStoreTests.swift`

**Interfaces:**
- Consumes: `SpikeWindowKey`, `SpikeGuardTracker`, `SpikeGuardUserAction`.
- Produces: `PersistedSpikeEvent` and actor methods
  `upsertSpikeEvent`, `activeSpikeEvents`, `setSpikeEventAction`,
  `endSpikeEvent`, `clearSpikeEvents`, and `pruneSpikeEvents`.

- [ ] **Step 1: Add failing migration, round-trip, retention, and privacy tests**

```swift
func testSpikeEventSchemaContainsOnlyAggregateColumns() async throws {
    let store = try temporaryStore()
    let columns = try sqliteColumns(table: "spike_events")
    XCTAssertEqual(Set(columns), Set([
        "event_id", "provider", "label", "resets_at", "started_at",
        "last_seen_at", "ended_at", "observed_rate", "baseline_median_rate",
        "baseline_p90_rate", "multiplier", "consumed_percent", "phase",
        "user_action", "remind_at",
    ]))
    for forbidden in ["project", "path", "session", "prompt", "response",
                      "tool", "transcript", "category"] {
        XCTAssertFalse(columns.contains { $0.localizedCaseInsensitiveContains(forbidden) })
    }
    _ = store
}

func testClearingSpikeEventsDoesNotDeleteSamplesOrActivityAttribution() async throws {
    let store = try temporaryStore()
    try await seedAllThreeKinds(store)
    try await store.clearSpikeEvents()
    let events = try await store.activeSpikeEvents()
    let samples = try await store.samples()
    let activity = try await store.activityAttribution(provider: .claude,
                                                        label: "5h",
                                                        resetsAt: reset)
    XCTAssertTrue(events.isEmpty)
    XCTAssertFalse(samples.isEmpty)
    XCTAssertFalse(activity.isEmpty)
}
```

Also prove additive migration of an existing database, upsert idempotence,
action/reminder update, exact provider/label/reset isolation, end state, pruning
at `last_seen_at < cutoff`, rollback after a forced constraint failure, and
unknown enum fallback to conservative values.

- [ ] **Step 2: Run `HistoryStoreTests` and verify RED**

```bash
cd NativeApp
xcodegen generate
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' \
  -only-testing:QuotaBarTests/HistoryStoreTests CODE_SIGNING_ALLOWED=NO
```

- [ ] **Step 3: Add the additive SQLite table**

```sql
CREATE TABLE IF NOT EXISTS spike_events (
  event_id TEXT PRIMARY KEY,
  provider TEXT NOT NULL,
  label TEXT NOT NULL,
  resets_at REAL NOT NULL DEFAULT 0,
  started_at REAL NOT NULL,
  last_seen_at REAL NOT NULL,
  ended_at REAL,
  observed_rate REAL NOT NULL,
  baseline_median_rate REAL NOT NULL,
  baseline_p90_rate REAL NOT NULL,
  multiplier REAL NOT NULL,
  consumed_percent REAL NOT NULL,
  phase TEXT NOT NULL,
  user_action TEXT NOT NULL,
  remind_at REAL
);

CREATE INDEX IF NOT EXISTS spike_events_by_window
  ON spike_events (provider, label, resets_at, last_seen_at);
```

- [ ] **Step 4: Implement actor-confined persistence methods**

```swift
struct PersistedSpikeEvent: Codable, Equatable, Sendable {
    let eventID: UUID
    let key: SpikeWindowKey
    let startedAt: Date
    let lastSeenAt: Date
    let endedAt: Date?
    let observedRate: Double
    let baselineMedianRate: Double
    let baselineP90Rate: Double
    let multiplier: Double
    let consumedPercent: Double
    let phase: SpikeGuardPhase
    let userAction: SpikeGuardUserAction
    let remindAt: Date?
}
```

Bind every value. Reject non-finite or negative numeric values before entering a
transaction. Decode unknown phase as `.unavailable` and unknown action as
`.none`. Never accept a contributor/session/project parameter.

- [ ] **Step 5: Run focused/full tests and diff checks**

Run `HistoryStoreTests`, all unit tests, and `git diff --check`.

- [ ] **Step 6: Conditional checkpoint**

If authorized, commit the three Task 3 files with
`feat: persist aggregate spike events`.

---

### Task 4: Transient project/session evidence from Claude and Codex

**Files:**
- Modify: `NativeApp/QuotaBar/Activity/ActivityEvidenceSource.swift`
- Modify: `NativeApp/QuotaBar/Activity/ClaudeActivityEvidenceSource.swift`
- Modify: `NativeApp/QuotaBar/Activity/CodexActivityEvidenceSource.swift`
- Modify: `NativeApp/QuotaBarTests/Activity/ClaudeActivityEvidenceSourceTests.swift`
- Modify: `NativeApp/QuotaBarTests/Activity/CodexActivityEvidenceSourceTests.swift`

**Interfaces:**
- Consumes: existing bounded JSONL readers and classifier.
- Produces: transient `ActivitySessionEvidence` values in
  `ActivityEvidenceBatch.sessions`.

- [ ] **Step 1: Add failing privacy, bounds, and lifecycle tests**

```swift
func testSessionEvidenceKeepsOnlyBoundedProjectDisplayName() async throws {
    let full = "/Users/private/work/" + String(repeating: "a", count: 100)
    try writeClaudeSession(cwd: full, userText: "debug failing tests")
    let batch = await source.scan(home: home, since: oldDate)
    let session = try XCTUnwrap(batch.sessions.first)
    XCTAssertEqual(session.projectName.count, 80)
    XCTAssertFalse(String(describing: batch).contains("/Users/private"))
}

func testResetClearsLaunchScopedSessionKeys() async throws {
    try writeCodexSession(cwd: "/tmp/fixture-project")
    let first = try XCTUnwrap(await source.scan(home: home, since: oldDate)
        .sessions.first)
    await source.reset()
    let second = try XCTUnwrap(await source.scan(home: home, since: oldDate)
        .sessions.first)
    XCTAssertNotEqual(first.sessionKey, second.sessionKey)
}
```

Add cases for missing/malformed/non-string `cwd`, control characters, empty
last component, 80-character boundary, inactive sessions, file rotation,
candidate eviction/re-entry, maximum 40 retained sessions, and proof that raw
paths/prompts/responses/tool payloads do not appear in emitted batch reflection.

- [ ] **Step 2: Run both adapter suites and verify RED**

```bash
cd NativeApp
xcodegen generate
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' \
  -only-testing:QuotaBarTests/ClaudeActivityEvidenceSourceTests \
  -only-testing:QuotaBarTests/CodexActivityEvidenceSourceTests \
  CODE_SIGNING_ALLOWED=NO
```

- [ ] **Step 3: Add the transient contract**

```swift
struct ActivitySessionEvidence: Equatable, Sendable {
    let provider: ProviderID
    let sessionKey: UInt64
    let projectName: String
    let lastActivityAt: Date
    let category: ActivityCategory
    let confidence: ActivityConfidence
}

struct ActivityEvidenceBatch: Equatable, Sendable {
    var segments: [ActivitySegmentEvidence] = []
    var sessions: [ActivitySessionEvidence] = []
    var filesOpened = 0
    var linesSkipped = 0
    var bytesRead = 0
    var succeeded = true
}
```

The contract comment must explicitly say `sessions` is transient and forbidden
from persistence, logging, diagnostics, notifications, and clipboard output.

- [ ] **Step 4: Extend each adapter without decoding new content fields**

Claude may decode only the top-level `cwd` string in addition to already
permitted fields. Codex may decode only `session_meta.payload.cwd`. Convert it
immediately:

```swift
func safeProjectDisplayName(_ cwd: String?) -> String? {
    guard let cwd, cwd.utf8.count <= 4_096 else { return nil }
    let name = URL(fileURLWithPath: cwd).lastPathComponent
        .unicodeScalars.filter { !$0.properties.isControl }
        .map(String.init).joined()
    let bounded = String(name.prefix(80)).trimmingCharacters(in: .whitespaces)
    return bounded.isEmpty ? nil : bounded
}
```

Maintain an actor-confined `[String: UInt64]` path-to-key registry and monotonic
randomized starting counter. Clear it on reset and evict it with the same
candidate set as reader cursors/pending state. Never expose the path key.

Emit one session per retained source file using its latest real user activity
timestamp/category. Sort by `lastActivityAt` descending and `sessionKey`
ascending; cap at 40. Do not emit a session without a safe project name.

- [ ] **Step 5: Run focused/full tests and privacy searches**

Run both adapter suites, all unit tests, `git diff --check`, and:

```bash
rg -n 'sessions|projectName|sessionKey' NativeApp/QuotaBar/Persistence \
  NativeApp/QuotaBar/Services/DiagnosticsExporter.swift
```

Expected: no persistence/diagnostics use of those transient fields.

- [ ] **Step 6: Conditional checkpoint**

If authorized, commit Task 4 files with `feat: expose transient spike evidence`.

---

### Task 5: One shared evidence scan for Activity Breakdown and Spike Guard

**Files:**
- Create: `NativeApp/QuotaBar/Activity/LocalActivityEvidenceCoordinator.swift`
- Modify: `NativeApp/QuotaBar/Activity/ActivityAttributionCoordinator.swift`
- Modify: `NativeApp/QuotaBar/App/AppEnvironment.swift`
- Modify: `NativeApp/QuotaBarTests/Activity/ActivityAttributionCoordinatorTests.swift`
- Create: `NativeApp/QuotaBarTests/Activity/LocalActivityEvidenceCoordinatorTests.swift`
- Modify: `NativeApp/QuotaBarTests/Features/ContextWiringTests.swift`

**Interfaces:**
- Consumes: existing `[any ActivityEvidenceSource]`, `HistoryStore.retention`.
- Produces: `LocalActivityEvidenceCoordinator.refresh(enabled:now:)` and an
  Activity Attribution refresh that consumes batches instead of scanning.

- [ ] **Step 1: Add failing shared-scan and independent-gating tests**

```swift
func testOneEvidenceScanFeedsAllConsumers() async {
    let source = CountingEvidenceSource(provider: .claude)
    let hub = LocalActivityEvidenceCoordinator(sources: [source], home: home)
    let batches = await hub.refresh(enabled: true, now: now)
    _ = batches[.claude]?.segments
    _ = batches[.claude]?.sessions
    XCTAssertEqual(await source.scanCount, 1)
}

func testDisabledHubResetsOnceAndReturnsNoBatches() async {
    let source = CountingEvidenceSource(provider: .claude)
    let hub = LocalActivityEvidenceCoordinator(sources: [source], home: home)
    _ = await hub.refresh(enabled: true, now: now)
    XCTAssertTrue(await hub.refresh(enabled: false, now: now).isEmpty)
    XCTAssertTrue(await hub.refresh(enabled: false, now: now).isEmpty)
    XCTAssertEqual(await source.resetCount, 1)
}
```

Add a ContextWiring test proving one source scan when both Activity Breakdown
and a fixture Spike Guard consumer are enabled, not two scans. Add source
failure isolation and deterministic provider-order tests.

- [ ] **Step 2: Run focused tests and verify RED**

Run `LocalActivityEvidenceCoordinatorTests`,
`ActivityAttributionCoordinatorTests`, and `ContextWiringTests`.

- [ ] **Step 3: Implement the shared hub**

```swift
actor LocalActivityEvidenceCoordinator {
    private let sources: [any ActivityEvidenceSource]
    private let home: URL
    private var wasEnabled = false

    init(sources: [any ActivityEvidenceSource], home: URL) {
        self.sources = sources
        self.home = home
    }

    func refresh(enabled: Bool, now: Date)
        async -> [ProviderID: ActivityEvidenceBatch] {
        guard enabled else {
            if wasEnabled { for source in sources { await source.reset() } }
            wasEnabled = false
            return [:]
        }
        wasEnabled = true
        let since = now.addingTimeInterval(-HistoryStore.retention)
        var result: [ProviderID: ActivityEvidenceBatch] = [:]
        for source in sources {
            result[source.provider] = await source.scan(home: home, since: since)
        }
        return result
    }

    func reset() async {
        for source in sources { await source.reset() }
        wasEnabled = false
    }
}
```

- [ ] **Step 4: Make Activity Attribution consume, not own, evidence sources**

Change its designated initializer to `init(history:settings:)` and its refresh
signature to:

```swift
func refresh(snapshots: [UsageSnapshot], now: Date,
             batches: [ProviderID: ActivityEvidenceBatch]) async
```

Use `batches[snapshot.provider] ?? ActivityEvidenceBatch()` for supported
providers. Preserve unsupported/failed/disabled presentation behavior. Remove
source reset from the attribution coordinator; shared-hub lifecycle owns it.

Wire `AppEnvironment.refreshActivity()` through the hub using only the current
Activity Breakdown consent for now. Task 6 expands the enable expression to
include Spike Guard.

- [ ] **Step 5: Verify focused/full suites**

Run the three focused suites, all unit tests, and `git diff --check`.

- [ ] **Step 6: Conditional checkpoint**

If authorized, commit Task 5 files with `refactor: share local activity scans`.

---

### Task 6: Spike Guard coordinator, consent, actions, and lifecycle

**Files:**
- Create: `NativeApp/QuotaBar/SpikeGuard/SpikeGuardCoordinator.swift`
- Modify: `NativeApp/QuotaBar/Persistence/SettingsStore.swift`
- Modify: `NativeApp/QuotaBar/App/AppEnvironment.swift`
- Create: `NativeApp/QuotaBarTests/SpikeGuard/SpikeGuardCoordinatorTests.swift`
- Modify: `NativeApp/QuotaBarTests/Persistence/SettingsStoreTests.swift`
- Modify: `NativeApp/QuotaBarTests/Features/ContextWiringTests.swift`

**Interfaces:**
- Consumes: Tasks 1-5 engines, history, advisor ranking, shared evidence batches.
- Produces: published assessments/contributors and action methods used by UI.

- [ ] **Step 1: Add failing consent, refresh, action, and privacy tests**

```swift
func testSpikeGuardConsentDefaultsOffAndDoesNotChangeOtherConsents() {
    let settings = store()
    XCTAssertFalse(settings.spikeGuardEnabled)
    settings.spikeGuardEnabled = true
    XCTAssertFalse(settings.activityBreakdownEnabled)
    XCTAssertFalse(settings.sessionEvidenceEnabled)
    XCTAssertFalse(settings.continuityEnabled)
    XCTAssertFalse(settings.alertsEnabled)
}

func testFailedEvidencePublishesUnavailableWithoutThrowing() async {
    let coordinator = makeCoordinator(history: seededHistory())
    await coordinator.refresh(snapshots: [snapshot], advisor: advisor,
                              batches: [.claude: ActivityEvidenceBatch(succeeded: false)],
                              now: now)
    XCTAssertEqual(coordinator.assessment(provider: .claude, label: "5h")?.phase,
                   .unavailable)
}

func testStoredEventNeverReceivesContributorValues() async throws {
    let store = RecordingSpikeStore()
    let coordinator = makeCoordinator(eventStore: store)
    await coordinator.refresh(snapshots: [snapshot], advisor: advisor,
                              batches: evidenceWithProjectSentinel, now: now)
    XCTAssertFalse(String(describing: store.events).contains("PRIVATE_PROJECT"))
}
```

Add tests for warmup, watching, active, reset, relaunch restoration, Expected,
Remind, Silence, clear history, disable/delete, no alternative, dominant
category confidence, contributor order/cap, and source failure isolation.

- [ ] **Step 2: Run focused tests and verify RED**

Run `SpikeGuardCoordinatorTests`, `SettingsStoreTests`, and
`ContextWiringTests`.

- [ ] **Step 3: Add the separate setting**

Add key `spikeGuardEnabled` and a Bool property defaulting to false. It must
send `objectWillChange` when changed and must not mutate any other setting.

- [ ] **Step 4: Implement the main-actor coordinator**

```swift
@MainActor
final class SpikeGuardCoordinator: ObservableObject {
    @Published private(set) var assessments: [SpikeWindowKey: SpikeGuardAssessment] = [:]
    @Published private(set) var contributors: [SpikeWindowKey: [SpikeContributor]] = [:]

    init(history: HistoryStore, settings: SettingsStore) {
        self.history = history
        self.settings = settings
    }

    func assessment(provider: ProviderID, label: String) -> SpikeGuardAssessment? {
        assessments.first { $0.key.provider == provider && $0.key.label == label }?.value
    }

    func refresh(snapshots: [UsageSnapshot], advisor: AdvisorSummary,
                 batches: [ProviderID: ActivityEvidenceBatch], now: Date) async
    func perform(_ action: SpikeGuardUserAction, for key: SpikeWindowKey,
                 now: Date) async
    func clearHistory() async
    func disable() async
}
```

Define `SpikeContributor` with only project display name, count, last activity,
category/confidence, and qualitative likelihood. Keep it solely in the
coordinator's published memory. Build at most five grouped rows from sessions
active within ten minutes.

```swift
struct SpikeContributor: Identifiable, Equatable, Sendable {
    enum Likelihood: String, Sendable {
        case likelyMajor = "likely major contributor"
        case possible = "possible contributor"
    }

    let id: String
    let projectName: String
    let sessionCount: Int
    let lastActivityAt: Date
    let category: ActivityCategory
    let confidence: ActivityConfidence
    let likelihood: Likelihood
}
```

On refresh, fetch history with `try? await history.samples(provider:label:since:)`,
calculate phase/baseline/current observation, restore matching aggregate event
state, evaluate, persist aggregate active/ended state, and publish. Every error
becomes `.unavailable` for only that window.

- [ ] **Step 5: Wire one post-usage local-insights refresh**

Replace the activity-only observer path with:

```swift
func refreshLocalInsights(now: Date = Date()) async {
    let enabled = settings.activityBreakdownEnabled || settings.spikeGuardEnabled
    let batches = await localActivityEvidence.refresh(enabled: enabled, now: now)
    await activity.refresh(snapshots: coordinator.snapshots, now: now,
                           batches: batches)
    await spikeGuard.refresh(snapshots: coordinator.snapshots,
                             advisor: coordinator.advisor,
                             batches: batches, now: now)
}
```

Turning one feature off keeps the hub alive if the other remains on. Turning
both off resets it. Disabling Spike Guard calls `clearSpikeEvents` and clears
transient coordinator state without touching activity attribution.

- [ ] **Step 6: Run focused/full tests**

Run the three focused suites, all unit tests, and `git diff --check`.

- [ ] **Step 7: Conditional checkpoint**

If authorized, commit Task 6 files with `feat: coordinate adaptive spike guard`.

---

### Task 7: Private spike notification planning

**Files:**
- Create: `NativeApp/QuotaBar/Services/SpikeGuardNotificationPlanning.swift`
- Modify: `NativeApp/QuotaBar/Services/NotificationService.swift`
- Modify: `NativeApp/QuotaBar/App/AppEnvironment.swift`
- Create: `NativeApp/QuotaBarTests/Services/SpikeGuardNotificationPlanningTests.swift`

**Interfaces:**
- Consumes: active assessments, persisted action/reminder state, global/provider
  alert settings.
- Produces: at most one `.spike` `NotificationPlanning.Alert` per event/reminder.

- [ ] **Step 1: Add failing private-wording and debounce tests**

```swift
func testActiveSpikeNotificationContainsNoProjectOrCategory() throws {
    let assessment = activeAssessment(sessionCount: 3, projectCount: 2)
    let result = SpikeGuardNotificationPlanning.plan(
        assessment: assessment, eventID: eventID,
        globalAlertsEnabled: true, providerAlertsEnabled: true,
        spikeGuardEnabled: true, alreadyNotified: false, now: now)
    let alert = try XCTUnwrap(result.alert)
    XCTAssertEqual(alert.kind, .spike)
    XCTAssertTrue(alert.body.contains("3 local sessions may be contributing"))
    for forbidden in ["RepWiser", "/Users/", "Build & edit", "session-123"] {
        XCTAssertFalse(alert.body.contains(forbidden))
    }
}
```

Add tests for global alerts off, provider alerts off, feature off, watching,
unavailable, duplicate active evaluation, reminder before/after ten minutes,
Expected, Silence, reset, and ended event.

- [ ] **Step 2: Run focused tests and verify RED**

Run only `SpikeGuardNotificationPlanningTests`.

- [ ] **Step 3: Add `.spike` and the pure planner**

Extend `NotificationPlanning.Kind` with `.spike`. Build IDs as
`spike:<event UUID>` and reminder IDs as `spike:<event UUID>:reminder`.

```swift
enum SpikeGuardNotificationPlanning {
    struct Result: Equatable, Sendable {
        let alert: NotificationPlanning.Alert?
        let markNotified: Bool
    }

    static func plan(assessment: SpikeGuardAssessment?, eventID: UUID?,
                     globalAlertsEnabled: Bool,
                     providerAlertsEnabled: Bool,
                     spikeGuardEnabled: Bool,
                     alreadyNotified: Bool,
                     now: Date) -> Result
}
```

Title: `<Provider> usage spike`. Body: `<impact>% used in <duration> -
<multiplier>x your normal pace. <N> local session(s) may be contributing. Open
QuotaBar to inspect.` Use existing duration/rounding helpers. Do not accept a
contributor array or project/category string as an argument.

- [ ] **Step 4: Deliver after Spike Guard refresh**

`AppEnvironment.refreshLocalInsights` asks the planner after the coordinator has
published/persisted the event, saves aggregate notified state through the
coordinator/store, and passes the alert to `NotificationService.deliver`.

- [ ] **Step 5: Run notification/full tests**

Run Spike Guard notification tests, existing `NotificationServiceTests`, all
unit tests, and `git diff --check`.

- [ ] **Step 6: Conditional checkpoint**

If authorized, commit Task 7 files with `feat: alert on sustained quota spikes`.

---

### Task 8: Presentation model and reusable Spike Guard card

**Files:**
- Create: `NativeApp/QuotaBar/Features/SpikeGuard/SpikeGuardPresentation.swift`
- Create: `NativeApp/QuotaBar/Features/SpikeGuard/SpikeGuardView.swift`
- Create: `NativeApp/QuotaBarTests/Features/SpikeGuardPresentationTests.swift`
- Create: `NativeApp/QuotaBarTests/Features/SpikeGuardViewTests.swift`

**Interfaces:**
- Consumes: assessment, transient contributors, current provider/window,
  recommended `RankedProvider`, global alert state.
- Produces: all user-facing strings and a SwiftUI card usable in menu bar and
  provider detail.

- [ ] **Step 1: Add failing state/copy/accessibility tests**

```swift
func testActivePresentationExplainsImpactAndRecommendation() {
    let value = SpikeGuardPresentation.make(
        assessment: activeAssessment(multiplier: 3.8, impact: 12,
                                     projected: 92),
        contributors: contributors,
        globalAlertsEnabled: true, now: now)
    XCTAssertEqual(value.state, .active)
    XCTAssertEqual(value.title, "Claude usage spike")
    XCTAssertTrue(value.summary.contains("12% in 9 minutes"))
    XCTAssertTrue(value.summary.contains("3.8x your usual pace"))
    XCTAssertTrue(value.recommendation.contains("Codex"))
    XCTAssertFalse(value.accessibilityLabel.contains("/Users/"))
}

func testProjectRowsNeverClaimExactQuota() {
    let value = presentationWithContributors()
    XCTAssertTrue(value.projects.allSatisfy {
        !$0.detail.contains("%")
            && ($0.detail.contains("likely") || $0.detail.contains("possible"))
    })
}
```

Cover disabled/hidden, warming, normal/hidden, watching, active, cooldown,
unavailable, alerts-disabled notice, one/many sessions, no alternative,
estimated-capacity disclosure, project cap/order, copy guidance, and every
accessibility label.

- [ ] **Step 2: Run focused tests and verify RED**

Run both new presentation/view suites.

- [ ] **Step 3: Add immutable presentation contracts**

```swift
struct SpikeGuardPresentation: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case hidden, warmingUp, watching, active, cooldown, unavailable
    }
    struct ProjectRow: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let sessionText: String
        let detail: String
    }

    let state: State
    let title: String
    let eyebrow: String?
    let summary: String
    let impactText: String?
    let rateText: String?
    let projectionText: String?
    let recommendation: String?
    let projects: [ProjectRow]
    let alertsDisabledNotice: String?
    let accessibilityLabel: String
}
```

Presentation owns every string and every rounded value. SwiftUI performs no
statistics or recommendation selection.

- [ ] **Step 4: Build the reusable card**

`SpikeGuardView` accepts presentation, compact/expanded style, an `isExpanded`
binding, and callbacks for Expected, Remind, Silence, View provider, and Copy
guidance. Reuse `DashboardCard`. Show no card for `.hidden`; show a compact
non-alarming row for `.warmingUp`, `.watching`, and `.unavailable`; show all
actions only when active/cooldown permits them.

Use `.accessibilityElement(children: .ignore)` plus the combined label. Add
visible focus rings and gate any expansion transition with
`accessibilityReduceMotion`.

- [ ] **Step 5: Run focused/full tests**

Run both new suites, all unit tests, and `git diff --check`.

- [ ] **Step 6: Conditional checkpoint**

If authorized, commit Task 8 files with `feat: present adaptive spike guard`.

---

### Task 9: Dashboard, menu bar, Settings, actions, fixtures, and diagnostics

**Files:**
- Modify: `NativeApp/QuotaBar/Features/Dashboard/ProviderDetailView.swift`
- Modify: `NativeApp/QuotaBar/Features/Dashboard/DashboardView.swift`
- Modify: `NativeApp/QuotaBar/Features/MenuBar/MenuBarView.swift`
- Modify: `NativeApp/QuotaBar/Features/Settings/SettingsView.swift`
- Modify: `NativeApp/QuotaBar/App/QuotaBarApp.swift`
- Modify: `NativeApp/QuotaBar/App/UIFixture.swift`
- Create: `NativeApp/QuotaBar/SpikeGuard/SpikeGuardActionService.swift`
- Modify: `NativeApp/QuotaBar/Services/DiagnosticsExporter.swift`
- Modify: `NativeApp/QuotaBarTests/Features/ProviderDetailViewTests.swift`
- Modify: `NativeApp/QuotaBarTests/Features/DashboardViewTests.swift`
- Modify: `NativeApp/QuotaBarTests/Features/MenuBarPresentationTests.swift`
- Modify: `NativeApp/QuotaBarTests/Features/SettingsViewTests.swift`
- Modify: `NativeApp/QuotaBarTests/Services/DiagnosticsExporterTests.swift`
- Create: `NativeApp/QuotaBarUITests/SpikeGuardUITests.swift`

**Interfaces:**
- Consumes: Tasks 6-8 coordinator/presentation/view.
- Produces: complete user flow and aggregate-only diagnostics.

- [ ] **Step 1: Add failing placement, settings, action, fixture, and diagnostics tests**

```swift
func testSpikeCardAppearsBetweenWindowsAndHistory() {
    let view = ProviderDetailView(row: fixtureRow, now: now)
    XCTAssertEqual(view.sectionOrder,
                   [.header, .windows, .spikeGuard, .history, .activity])
}

func testSettingsExplainsTransientProjectNamesAndIndependentConsent() {
    XCTAssertTrue(SettingsView.spikeGuardCopy.contains("Project names"))
    XCTAssertTrue(SettingsView.spikeGuardCopy.contains("memory"))
    XCTAssertNotEqual(SettingsView.spikeGuardCopy,
                      SettingsView.activityPaneCopy)
}

func testDiagnosticsExposeOnlyAggregateHealth() throws {
    let json = try diagnostics(spikeGuardEnabled: true,
                               stateCounts: ["active": 1], refreshSucceeded: true)
    XCTAssertTrue(json.contains("spike_guard"))
    for forbidden in ["RepWiser", "project", "session", "observed_rate",
                      "multiplier", "event_id"] {
        XCTAssertFalse(json.localizedCaseInsensitiveContains(forbidden))
    }
}
```

Add tests for menu-bar active-only placement, View provider navigation, every
action callback, clipboard aggregate-only wording, setting enable/disable/clear,
global-alert notice, fixture never opening real home, UI accessibility IDs, and
Reduced Motion.

- [ ] **Step 2: Run focused tests and verify RED**

Run provider detail, menu bar, settings, dashboard, diagnostics, and new Spike
Guard UI tests.

- [ ] **Step 3: Integrate the cards**

Add `.spikeGuard` to `ProviderDetailView.Section` between `.windows` and
`.history`. Pass a per-provider presentation from `QuotaBarApp` through
`DashboardView`. Add the compact card above menu-bar provider rows only when
state is active or cooldown with a visible event.

View-provider updates `environment.dashboardSelection` using the existing
provider navigation route. Do not create a new sidebar page.

- [ ] **Step 4: Add settings and lifecycle controls**

In the Activity pane, add the exact copy:

```text
Adaptive Spike Guard
Warn when Claude or Codex uses quota much faster than your normal pace.
Project names are used only in memory to explain likely contributors.
```

Add the off-by-default toggle, a global-alerts-disabled notice, and Clear Spike
Guard History. Route all lifecycle changes through `AppEnvironment`; the view
must not directly clear databases or coordinator memory.

- [ ] **Step 5: Implement safe actions**

`SpikeGuardActionService` provides only:

```swift
@MainActor
final class SpikeGuardActionService {
    init(clipboard: any ClipboardWriting = PasteboardClipboard())

    @discardableResult
    func copySwitchGuidance(from provider: ProviderID,
                            to alternative: RankedProvider) -> Bool
}
```

Clipboard text is `Pause new <source> work and continue in <target>; QuotaBar
shows safer capacity there.` If no alternative exists, omit the copy action.
Never accept a contributor/project parameter.
View-provider navigation is a UI callback that assigns
`environment.dashboardSelection = .provider(alternative.provider)`; it does not
belong in the clipboard service.

- [ ] **Step 6: Add a synthetic UI fixture**

Add `.spikeGuard` to `UIFixture`. Seed at least eight historical observations
across two days, three current anomalous samples, and synthetic in-memory
session evidence for `RepWiser` and `SchemaStruct`. The fixture must inject fake
sources and never read `NSHomeDirectory()`.

Add UI tests that launch the fixture and assert the active card, 3.8x copy,
project rows after Inspect, action identifiers, and no project name in the
notification preview.

- [ ] **Step 7: Extend diagnostics with health counts only**

Add:

```swift
struct SpikeGuardDiagnostics: Codable {
    let enabled: Bool
    let lastRefreshSucceeded: Bool?
    let stateCounts: [String: Int]
    let activeEventCount: Int
}
```

Do not include providers, labels, rates, multipliers, timestamps, actions,
event IDs, categories, session/project counts, or contributor values.

- [ ] **Step 8: Run focused/full/UI verification**

```bash
cd NativeApp
xcodegen generate
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' -only-testing:QuotaBarTests \
  CODE_SIGNING_ALLOWED=NO
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' \
  -only-testing:QuotaBarUITests/SpikeGuardUITests \
  CODE_SIGNING_ALLOWED=NO
```

Run `git diff --check`.

- [ ] **Step 9: Conditional checkpoint**

If authorized, commit Task 9 files with `feat: integrate adaptive spike guard`.

---

### Task 10: Privacy documentation, live schema validation, and release gates

**Files:**
- Modify: `README.md`
- Modify: `CHANGELOG.md`
- Modify: `docs/privacy.md`
- Modify: `docs/trust.md`
- Modify: `docs/provider-support.md`
- Modify: `docs/support.md`
- Modify: `packaging/homebrew/quotabar.rb`
- Modify: `NativeApp/QuotaBarTests/Context/DocumentationTests.swift`

**Interfaces:**
- Consumes: completed feature behavior.
- Produces: auditable public claims and release evidence.

- [ ] **Step 1: Add failing documentation contract tests**

```swift
func testPrivacyDocumentsSpikeGuardStorageAndTransientEvidence() throws {
    let privacy = try repositoryText("docs/privacy.md")
    XCTAssertTrue(privacy.contains("Adaptive Spike Guard"))
    XCTAssertTrue(privacy.contains("off by default"))
    XCTAssertTrue(privacy.contains("Project names"))
    XCTAssertTrue(privacy.contains("memory"))
    XCTAssertTrue(privacy.contains("14 days"))
    XCTAssertTrue(privacy.contains("never stops"))
}

func testProviderSupportLimitsSpikeGuardToClaudeAndCodex() throws {
    let support = try repositoryText("docs/provider-support.md")
    XCTAssertTrue(support.contains("Claude"))
    XCTAssertTrue(support.contains("Codex"))
    XCTAssertTrue(support.contains("Grok and Gemini"))
}
```

- [ ] **Step 2: Update public documentation with exact limitations**

Document:

- off-by-default independent consent;
- measured Claude/Codex support only;
- adaptive baseline and sustained/3% gates;
- project names/session keys are memory-only;
- exact aggregate SQLite fields and 14-day retention;
- notification text excludes project names;
- contributor claims are correlation, not exact attribution;
- all user actions and the fact QuotaBar cannot control CLI processes;
- warmup, unavailable, estimated, and failed-evidence behavior;
- clear-on-disable semantics.

Trust commands must inspect `PRAGMA table_info(spike_events)`, diagnostics JSON,
notification-planner arguments, and outbound network strings without printing
local transcript content.

- [ ] **Step 3: Perform live format validation without content output**

Against local Claude and Codex files, run a schema-only validator that prints
only counts and Boolean field-presence results. It must never print paths,
project names, session IDs, prompts, responses, commands, or tool payloads.

Validate:

- Claude has bounded string `cwd` on supported real records;
- Codex has bounded `session_meta.payload.cwd`;
- unsupported/malformed shapes fail closed;
- adapter scan summaries expose only counts;
- project display name is the last component and full paths do not survive.

If a current provider format does not support the documented field, change that
provider to unavailable for contributor explanation; do not broaden decoding.

- [ ] **Step 4: Run the complete verification matrix**

```bash
cd NativeApp
xcodegen generate
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' -only-testing:QuotaBarTests \
  CODE_SIGNING_ALLOWED=NO
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' -only-testing:QuotaBarUITests \
  CODE_SIGNING_ALLOWED=NO
xcodebuild build -project QuotaBar.xcodeproj -scheme QuotaBar \
  -configuration Debug -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO
xcodebuild build -project QuotaBar.xcodeproj -scheme QuotaBar \
  -configuration Release -destination 'generic/platform=macOS' \
  ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO \
  UPDATE_BASE_URL=https://example.invalid SPARKLE_PUBLIC_KEY=placeholder
cd ..
git diff --check
```

Also run privacy searches:

```bash
rg -n 'projectName|sessionKey|cwd' NativeApp/QuotaBar/Persistence \
  NativeApp/QuotaBar/Services/DiagnosticsExporter.swift
rg -n 'stop|kill|pause|resume|Process\(' NativeApp/QuotaBar/SpikeGuard \
  NativeApp/QuotaBar/Features/SpikeGuard
```

Review every hit. The first command must find no transient-field persistence or
diagnostics output. The second may find user-facing words such as "pause
background work" but no process-control implementation.

- [ ] **Step 5: Final scope and privacy review**

Confirm:

- all acceptance criteria in the design spec map to passing tests;
- no project/session value reaches SQLite, UserDefaults, diagnostics,
  notification body, logs, or clipboard;
- the evidence hub performs one scan per refresh;
- both consent toggles remain independent;
- failures remain isolated;
- only requested files changed;
- unrelated worktree modifications remain intact.

- [ ] **Step 6: Conditional final checkpoint**

If the user authorizes commits, stage only Adaptive Spike Guard files and the
intentional shared-evidence changes, verify Git identity with
`git var GIT_AUTHOR_IDENT`, then commit with `feat: add adaptive spike guard`.
Do not push, merge, or deploy without separate authorization.
