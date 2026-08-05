# Provider Activity Attribution Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add an opt-in, privacy-preserving Activity Breakdown below each provider's History card whose purpose rows reconcile exactly to the selected quota window's provider-reported total.

**Architecture:** Bounded Claude and Codex evidence sources classify one user-turn segment at a time using a pure deterministic classifier, return only aggregate-safe evidence, and discard raw text. A pure attribution engine maps positive provider-window history deltas onto that evidence, persists only category-level interval aggregates in the existing SQLite store, and feeds a presentation-only SwiftUI component. Unsupported or ambiguous usage remains visibly Unclassified; the feature never changes forecasting or provider recommendations.

**Tech Stack:** Swift 6, SwiftUI, Swift Charts-compatible presentation patterns, Foundation, SQLite3 through the existing `SQLiteDatabase`, XCTest, XcodeGen, macOS 13+.

## Global Constraints

- Activity Breakdown is off by default and uses consent separate from Context Ledger evidence and Continuity Mode.
- Read only real Claude/Codex user text, message timestamps, safe tool names/timestamps, and optional usage totals; never extract assistant prose, tool input/output, shell commands, paths, project names, file contents, diffs, credentials, or plaintext vendor session IDs.
- Raw text dies inside the classification call. Persist only provider/window/time/category/quota-delta/confidence aggregates for at most 14 days.
- Classification is local and deterministic: no network call, model invocation, downloaded classifier, analytics, or new package.
- Grok and Gemini remain fully Unclassified until independently verified local evidence exists.
- Display rows use fixed category order and add exactly to the selected provider total after 0.1% largest-remainder rounding.
- Use **Current 5-hour window**, not **Today**, because provider quota windows need not align with calendar days.
- Activity attribution never changes usage fetch, forecast, Planner, subscription, notification, Context, Continuity, or provider-ranking math.
- Preserve all pre-existing user work. Before every integration task, re-run `git status --short` and inspect the live diff of each file being edited.
- Known overlapping modified files include `AppEnvironment.swift`, `QuotaBarApp.swift`, `UIFixture.swift`, `DashboardView.swift`, `ProviderDetailView.swift`, and `SettingsStore.swift`; merge into their current contents and never restore or replace them wholesale.
- `NativeApp/project.yml` is authoritative. Run `xcodegen generate` after adding files.
- Do not commit during execution unless the user explicitly authorizes commits. The commit steps below are checkpoints to use only after that authorization.
- Never add AI/model attribution or a `Co-Authored-By` trailer.

## File Structure

### New production files

- `NativeApp/QuotaBar/Activity/ActivityAttributionModels.swift` — stable categories, safe segment evidence, persisted slice models, breakdown results, limits.
- `NativeApp/QuotaBar/Activity/ActivityClassifier.swift` — pure local purpose classification.
- `NativeApp/QuotaBar/Activity/ActivityEvidenceSource.swift` — async source protocol, safe batch, bounded JSONL tail reader.
- `NativeApp/QuotaBar/Activity/ClaudeActivityEvidenceSource.swift` — Claude JSONL segmentation and usage weights.
- `NativeApp/QuotaBar/Activity/CodexActivityEvidenceSource.swift` — Codex rollout segmentation and usage weights.
- `NativeApp/QuotaBar/Activity/ActivityAttributionEngine.swift` — interval allocation, reconciliation, coverage, and exact display rounding.
- `NativeApp/QuotaBar/Activity/ActivityAttributionCoordinator.swift` — opt-in orchestration and published provider breakdowns.
- `NativeApp/QuotaBar/Features/Dashboard/ActivityBreakdownPresentation.swift` — all display strings, states, row order, and accessibility copy.
- `NativeApp/QuotaBar/Features/Dashboard/ActivityBreakdownView.swift` — the standalone SwiftUI card.

### New tests and fixtures

- `NativeApp/QuotaBarTests/Activity/ActivityClassifierTests.swift`
- `NativeApp/QuotaBarTests/Activity/ActivityAttributionEngineTests.swift`
- `NativeApp/QuotaBarTests/Activity/ActivityEvidenceTailerTests.swift`
- `NativeApp/QuotaBarTests/Activity/ClaudeActivityEvidenceSourceTests.swift`
- `NativeApp/QuotaBarTests/Activity/CodexActivityEvidenceSourceTests.swift`
- `NativeApp/QuotaBarTests/Activity/ActivityAttributionCoordinatorTests.swift`
- `NativeApp/QuotaBarTests/Features/ActivityBreakdownPresentationTests.swift`
- `NativeApp/QuotaBarTests/Features/ActivityBreakdownViewTests.swift`
- `NativeApp/QuotaBarTests/Fixtures/activity-home/` — sanitized Claude/Codex JSONL only.

### Existing files changed

- `NativeApp/QuotaBar/Persistence/HistoryStore.swift`
- `NativeApp/QuotaBar/Persistence/SettingsStore.swift`
- `NativeApp/QuotaBar/App/AppEnvironment.swift`
- `NativeApp/QuotaBar/App/QuotaBarApp.swift`
- `NativeApp/QuotaBar/App/UIFixture.swift`
- `NativeApp/QuotaBar/Features/Dashboard/DashboardView.swift`
- `NativeApp/QuotaBar/Features/Dashboard/ProviderDetailView.swift`
- `NativeApp/QuotaBar/Features/Settings/SettingsControls.swift`
- `NativeApp/QuotaBar/Features/Settings/SettingsView.swift`
- `NativeApp/QuotaBar/Services/DiagnosticsExporter.swift`
- `NativeApp/QuotaBarTests/Persistence/HistoryStoreTests.swift`
- `NativeApp/QuotaBarTests/Persistence/SettingsStoreTests.swift`
- `NativeApp/QuotaBarTests/Features/ProviderDetailViewTests.swift`
- `NativeApp/QuotaBarTests/Features/SettingsPresentationTests.swift`
- `NativeApp/QuotaBarTests/Features/SettingsViewTests.swift`
- `NativeApp/QuotaBarTests/Features/ContextWiringTests.swift`
- `NativeApp/QuotaBarTests/Services/DiagnosticsExporterTests.swift`
- `README.md`, `docs/privacy.md`, `docs/trust.md`, `docs/support.md`, `docs/provider-support.md`, `CHANGELOG.md`

---

### Task 1: Stable activity domain and deterministic classifier

**Files:**
- Create: `NativeApp/QuotaBar/Activity/ActivityAttributionModels.swift`
- Create: `NativeApp/QuotaBar/Activity/ActivityClassifier.swift`
- Create: `NativeApp/QuotaBarTests/Activity/ActivityClassifierTests.swift`

**Interfaces:**
- Consumes: `ProviderID`, `Date`.
- Produces: `ActivityCategory`, `ActivityConfidence`, `ActivityClassification`, `ActivitySegmentEvidence`, `ActivityClassifier.classify(userText:toolNames:)`.

- [ ] **Step 1: Write failing taxonomy and classifier tests**

```swift
import XCTest
@testable import QuotaBar

final class ActivityClassifierTests: XCTestCase {
    private let classifier = ActivityClassifier()

    func testStableDisplayOrderContainsEveryCategoryOnce() {
        XCTAssertEqual(ActivityCategory.displayOrder,
            [.buildEdit, .debugTest, .planDesign, .reviewExplain,
             .researchExplore, .unclassified])
    }

    func testClearPurposesClassifyWithoutReadingAssistantText() {
        XCTAssertEqual(classifier.classify(
            userText: "Implement the settings screen and update the tests",
            toolNames: ["Read", "Edit", "Write"]).category, .buildEdit)
        XCTAssertEqual(classifier.classify(
            userText: "Find why this XCTest crashes and fix the failure",
            toolNames: ["Read", "Bash", "Edit"]).category, .debugTest)
        XCTAssertEqual(classifier.classify(
            userText: "Design the persistence architecture and write a plan",
            toolNames: ["Read"]).category, .planDesign)
        XCTAssertEqual(classifier.classify(
            userText: "Review this pull request and explain the risks",
            toolNames: ["Read", "Grep"]).category, .reviewExplain)
        XCTAssertEqual(classifier.classify(
            userText: "Research the official documentation and compare options",
            toolNames: ["WebSearch", "WebFetch"]).category, .researchExplore)
    }

    func testDominanceAndAmbiguityStayHonest() {
        XCTAssertEqual(classifier.classify(
            userText: "Fix the failing test in the feature I just built",
            toolNames: ["Edit", "Bash"]).category, .debugTest)
        XCTAssertEqual(classifier.classify(
            userText: "Research this, design three options, implement one, and review it",
            toolNames: []).category, .unclassified)
        XCTAssertEqual(classifier.classify(userText: "hello", toolNames: []).category,
                       .unclassified)
    }

    func testToolNamesCannotOverrideAnUnclearIntentByThemselves() {
        let result = classifier.classify(userText: "continue", toolNames: ["Edit"])
        XCTAssertEqual(result.category, .unclassified)
        XCTAssertEqual(result.confidence, .unclassified)
    }
}
```

- [ ] **Step 2: Generate the project and verify RED**

Run:

```bash
cd NativeApp
xcodegen generate
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' \
  -only-testing:QuotaBarTests/ActivityClassifierTests \
  CODE_SIGNING_ALLOWED=NO
```

Expected: compile failure because the activity types do not exist.

- [ ] **Step 3: Add the exact domain contracts**

```swift
import Foundation

enum ActivityCategory: String, Codable, CaseIterable, Hashable, Sendable {
    case buildEdit = "build_edit"
    case debugTest = "debug_test"
    case planDesign = "plan_design"
    case reviewExplain = "review_explain"
    case researchExplore = "research_explore"
    case unclassified

    static let displayOrder: [Self] = [
        .buildEdit, .debugTest, .planDesign, .reviewExplain,
        .researchExplore, .unclassified,
    ]
}

enum ActivityConfidence: String, Codable, Hashable, Sendable {
    case high, medium, unclassified

    static func lowest(_ values: some Sequence<Self>) -> Self {
        values.min { rank($0) < rank($1) } ?? .unclassified
    }

    private static func rank(_ value: Self) -> Int {
        switch value { case .unclassified: 0; case .medium: 1; case .high: 2 }
    }
}

struct ActivityClassification: Equatable, Sendable {
    let category: ActivityCategory
    let confidence: ActivityConfidence
}

struct ActivitySegmentEvidence: Equatable, Sendable {
    let provider: ProviderID
    let startedAt: Date
    let endedAt: Date
    let category: ActivityCategory
    let confidence: ActivityConfidence
    let usageWeight: Double?
}

enum ActivityAttributionLimits {
    static let candidateFilesPerSource = 40
    static let transcriptTailBytes = 2 * 1_024 * 1_024
    static let maximumUserTextCharacters = 4_000
    static let maximumToolNamesPerSegment = 200
    static let maximumSegmentsPerFile = 2_000
}
```

- [ ] **Step 4: Implement scored local classification**

Use fixed rule groups and a minimum winning margin; do not use assistant text or tool inputs:

```swift
import Foundation

struct ActivityClassifier: Sendable {
    private struct Rule: Sendable {
        let category: ActivityCategory
        let phrases: [String]
    }

    private static let rules: [Rule] = [
        Rule(category: .debugTest, phrases: [
            "debug", "fix the error", "fix the failure", "failing test",
            "crash", "exception", "stack trace", "root cause", "reproduce",
        ]),
        Rule(category: .buildEdit, phrases: [
            "implement", "build", "create", "add a feature", "refactor",
            "modify", "update the code", "write the code",
        ]),
        Rule(category: .planDesign, phrases: [
            "plan", "design", "architecture", "specification", "brainstorm",
            "wireframe", "proposal",
        ]),
        Rule(category: .reviewExplain, phrases: [
            "review", "audit", "explain", "summarize", "analyse", "analyze",
            "feedback", "what does", "why does",
        ]),
        Rule(category: .researchExplore, phrases: [
            "research", "look up", "documentation", "compare", "explore",
            "investigate options", "find out",
        ]),
    ]

    func classify(userText: String, toolNames: [String]) -> ActivityClassification {
        let text = String(userText.prefix(
            ActivityAttributionLimits.maximumUserTextCharacters)).lowercased()
        guard text.count >= 6 else {
            return ActivityClassification(category: .unclassified,
                                          confidence: .unclassified)
        }

        var scores = Dictionary(uniqueKeysWithValues:
            ActivityCategory.displayOrder.map { ($0, 0) })
        for rule in Self.rules {
            scores[rule.category, default: 0] += rule.phrases.reduce(0) {
                $0 + (text.contains($1) ? 3 : 0)
            }
        }

        let boundedTools = toolNames.prefix(
            ActivityAttributionLimits.maximumToolNamesPerSegment)
            .map { $0.lowercased() }
        let hasWrite = boundedTools.contains {
            ["edit", "write", "apply_patch", "notebookedit"].contains($0)
        }
        let hasSearch = boundedTools.contains {
            ["websearch", "webfetch", "search", "grep", "glob"].contains($0)
        }
        if hasWrite, scores[.buildEdit, default: 0] > 0 {
            scores[.buildEdit, default: 0] += 2
        }
        if hasWrite, scores[.debugTest, default: 0] > 0 {
            scores[.debugTest, default: 0] += 2
        }
        if hasSearch, scores[.researchExplore, default: 0] > 0 {
            scores[.researchExplore, default: 0] += 1
        }

        let ranked = scores
            .filter { $0.key != .unclassified }
            .sorted { lhs, rhs in
                lhs.value == rhs.value
                    ? ActivityCategory.displayOrder.firstIndex(of: lhs.key)!
                        < ActivityCategory.displayOrder.firstIndex(of: rhs.key)!
                    : lhs.value > rhs.value
            }
        guard let winner = ranked.first, winner.value >= 3 else {
            return ActivityClassification(category: .unclassified,
                                          confidence: .unclassified)
        }
        let runnerUp = ranked.dropFirst().first?.value ?? 0
        guard winner.value - runnerUp >= 2 else {
            return ActivityClassification(category: .unclassified,
                                          confidence: .unclassified)
        }
        return ActivityClassification(category: winner.key,
            confidence: winner.value >= 6 ? .high : .medium)
    }
}
```

- [ ] **Step 5: Run focused and full unit gates**

Run the focused command from Step 2, then:

```bash
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' \
  -only-testing:QuotaBarTests CODE_SIGNING_ALLOWED=NO
```

Expected: all tests pass.

- [ ] **Step 6: Commit checkpoint only if authorized**

```bash
git add NativeApp/QuotaBar/Activity/ActivityAttributionModels.swift \
  NativeApp/QuotaBar/Activity/ActivityClassifier.swift \
  NativeApp/QuotaBarTests/Activity/ActivityClassifierTests.swift \
  NativeApp/QuotaBar.xcodeproj
git commit -m "feat(activity): classify local work purpose"
```

### Task 2: Pure quota-delta allocation and exact reconciliation

**Files:**
- Modify: `NativeApp/QuotaBar/Activity/ActivityAttributionModels.swift`
- Create: `NativeApp/QuotaBar/Activity/ActivityAttributionEngine.swift`
- Create: `NativeApp/QuotaBarTests/Activity/ActivityAttributionEngineTests.swift`

**Interfaces:**
- Consumes: `[ActivitySample]`, `[ActivitySegmentEvidence]`, `UsageSnapshot`, window label.
- Produces: `ActivityWindowKey`, `ActivityAttributionSlice`, `ActivityBreakdown`, `ActivityAttributionEngine.allocate(samples:segments:)`, `ActivityAttributionEngine.reconcile(snapshot:label:slices:liveSegmentCount:)`.

- [ ] **Step 1: Write failing allocation tests**

Cover these cases with fixed dates: first-observed 3% baseline → Unclassified;
one Build segment receives a 2% rise; two fully weighted segments split 1:3;
missing one weight makes the whole interval Unclassified; reset timestamps never
mix; a downward correction adds no negative slice; 5-hour and weekly labels stay
independent.

```swift
func testOneSegmentReceivesPositiveDeltaAfterUnclassifiedBaseline() throws {
    let samples = [sample(at: 0, used: 3), sample(at: 60, used: 5)]
    let segment = ActivitySegmentEvidence(
        provider: .claude, startedAt: date(10), endedAt: date(50),
        category: .buildEdit, confidence: .high, usageWeight: 100)

    let slices = ActivityAttributionEngine().allocate(
        samples: samples, segments: [segment])

    XCTAssertEqual(slices.map(\.category), [.unclassified, .buildEdit])
    XCTAssertEqual(slices.map(\.quotaDelta), [3, 2])
}

func testDisplayedRowsUseLargestRemainderAndAddExactlyToTotal() throws {
    let breakdown = ActivityAttributionEngine().reconcile(
        snapshot: snapshot(used: 10), label: "5h",
        slices: slices([3.34, 3.33, 3.33]), liveSegmentCount: 3)
    let value = try XCTUnwrap(breakdown)
    XCTAssertEqual(value.rows.map(\.percent), [3.4, 3.3, 3.3, 0, 0, 0])
    XCTAssertEqual(value.rows.reduce(0) { $0 + $1.percent }, 10, accuracy: 0.0001)
}
```

- [ ] **Step 2: Run focused tests and verify RED**

```bash
cd NativeApp
xcodegen generate
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' \
  -only-testing:QuotaBarTests/ActivityAttributionEngineTests \
  CODE_SIGNING_ALLOWED=NO
```

Expected: compile failure for missing attribution types and engine.

- [ ] **Step 3: Add persisted and presentation-safe models**

```swift
struct ActivityWindowKey: Codable, Equatable, Hashable, Sendable {
    let provider: ProviderID
    let label: String
    let resetsAt: Date?
}

struct ActivityAttributionSlice: Codable, Equatable, Sendable {
    let intervalStart: Date
    let intervalEnd: Date
    let window: ActivityWindowKey
    let category: ActivityCategory
    let quotaDelta: Double
    let confidence: ActivityConfidence
}

struct ActivityBreakdownRow: Equatable, Identifiable, Sendable {
    let category: ActivityCategory
    let percent: Double
    let shareOfUsage: Double
    let confidence: ActivityConfidence
    var id: ActivityCategory { category }
}

struct ActivityBreakdown: Equatable, Sendable {
    let window: ActivityWindowKey
    let totalPercent: Double
    let approximateTotal: Bool
    let rows: [ActivityBreakdownRow]
    let classifiedCoverage: Double?
    let liveSegmentCount: Int?
    let reconciledDown: Bool
}
```

- [ ] **Step 4: Implement interval allocation**

Implement these exact rules in `ActivityAttributionEngine`:

```swift
struct ActivityAttributionEngine: Sendable {
    func allocate(samples: [ActivitySample],
                  segments: [ActivitySegmentEvidence]) -> [ActivityAttributionSlice] {
        let grouped = Dictionary(grouping: samples) {
            ActivityWindowKey(provider: $0.provider, label: $0.label,
                              resetsAt: $0.resetsAt)
        }
        return grouped.flatMap { key, values in
            let ordered = values.sorted { $0.timestamp < $1.timestamp }
            guard let first = ordered.first else { return [] }
            var output: [ActivityAttributionSlice] = []
            if first.usedPercent > 0 {
                output.append(slice(first.usedPercent, .unclassified,
                                    .unclassified, first.timestamp,
                                    first.timestamp, key))
            }
            for (previous, current) in zip(ordered, ordered.dropFirst()) {
                let delta = max(0, current.usedPercent - previous.usedPercent)
                guard delta > 0.000_001 else { continue }
                let matching = segments.filter {
                    $0.provider == key.provider
                        && $0.startedAt < current.timestamp
                        && $0.endedAt > previous.timestamp
                }
                output += allocate(delta: delta, matching: matching,
                    from: previous.timestamp, to: current.timestamp, window: key)
            }
            return output
        }
        .sorted { ($0.intervalStart, $0.window.label, $0.category.rawValue)
            < ($1.intervalStart, $1.window.label, $1.category.rawValue) }
    }

    private func allocate(delta: Double, matching: [ActivitySegmentEvidence],
                          from start: Date, to end: Date,
                          window: ActivityWindowKey) -> [ActivityAttributionSlice] {
        guard !matching.isEmpty else {
            return [slice(delta, .unclassified, .unclassified, start, end, window)]
        }
        if matching.count == 1, let only = matching.first {
            return [slice(delta, only.category, only.confidence, start, end, window)]
        }
        let weighted = matching.compactMap { item -> (ActivitySegmentEvidence, Double)? in
            guard let weight = item.usageWeight, weight > 0 else { return nil }
            return (item, weight)
        }
        guard weighted.count == matching.count else {
            return [slice(delta, .unclassified, .unclassified, start, end, window)]
        }
        let totalWeight = weighted.reduce(0) { $0 + $1.1 }
        let byCategory = Dictionary(grouping: weighted, by: { $0.0.category })
        return byCategory.map { category, entries in
            let weight = entries.reduce(0) { $0 + $1.1 }
            return slice(delta * weight / totalWeight, category,
                         ActivityConfidence.lowest(entries.map { $0.0.confidence }),
                         start, end, window)
        }
    }
}
```

Add a private `slice` constructor so every emitted delta is finite and
non-negative; precondition failures remain in tests, not user-facing runtime.

- [ ] **Step 5: Implement reconciliation and exact 0.1% rounding**

`reconcile` must select only slices matching the snapshot provider, label, and
current `resetsAt`; group by category; add a shortfall to Unclassified; scale all
groups down when their sum exceeds the vendor total; then distribute display
ticks using largest fractional remainder. Keep all six rows in
`ActivityCategory.displayOrder`, including zero rows.

```swift
func reconcile(snapshot: UsageSnapshot, label: String,
               slices: [ActivityAttributionSlice],
               liveSegmentCount: Int? = nil) -> ActivityBreakdown? {
    guard let window = snapshot.window(labelled: label) else { return nil }
    let key = ActivityWindowKey(provider: snapshot.provider, label: label,
                                resetsAt: window.resetsAt)
    var totals = Dictionary(uniqueKeysWithValues:
        ActivityCategory.displayOrder.map { ($0, 0.0) })
    let matching = slices.filter { $0.window == key }
    for item in matching { totals[item.category, default: 0] += item.quotaDelta }
    let raw = totals.values.reduce(0, +)
    var reconciledDown = false
    if raw < window.usedPercent {
        totals[.unclassified, default: 0] += window.usedPercent - raw
    } else if raw > window.usedPercent, raw > 0 {
        reconciledDown = true
        for category in ActivityCategory.displayOrder {
            totals[category, default: 0] *= window.usedPercent / raw
        }
    }
    let rounded = Self.largestRemainder(totals, total: window.usedPercent)
    let classified = ActivityCategory.displayOrder
        .filter { $0 != .unclassified }
        .reduce(0) { $0 + (rounded[$1] ?? 0) }
    let rows = ActivityCategory.displayOrder.map { category in
        let percent = rounded[category] ?? 0
        return ActivityBreakdownRow(
            category: category, percent: percent,
            shareOfUsage: window.usedPercent > 0 ? percent / window.usedPercent : 0,
            confidence: ActivityConfidence.lowest(
                matching.filter { $0.category == category }.map(\.confidence)))
    }
    return ActivityBreakdown(
        window: key, totalPercent: (window.usedPercent * 10).rounded() / 10,
        approximateTotal: window.approximate, rows: rows,
        classifiedCoverage: window.usedPercent > 0 ? classified / window.usedPercent : nil,
        liveSegmentCount: liveSegmentCount, reconciledDown: reconciledDown)
}
```

Implement `largestRemainder` using integer tenths and stable category-order tie
breaking:

```swift
private static func largestRemainder(
    _ raw: [ActivityCategory: Double], total: Double
) -> [ActivityCategory: Double] {
    let targetTicks = max(0, Int((total * 10).rounded()))
    var ticks: [ActivityCategory: Int] = [:]
    var fractions: [(ActivityCategory, Double, Int)] = []
    for (index, category) in ActivityCategory.displayOrder.enumerated() {
        let exact = max(0, raw[category] ?? 0) * 10
        let base = Int(floor(exact))
        ticks[category] = base
        fractions.append((category, exact - Double(base), index))
    }
    var remaining = targetTicks - ticks.values.reduce(0, +)
    for item in fractions.sorted(by: {
        $0.1 == $1.1 ? $0.2 < $1.2 : $0.1 > $1.1
    }) where remaining > 0 {
        ticks[item.0, default: 0] += 1
        remaining -= 1
    }
    while remaining < 0 {
        guard let category = ActivityCategory.displayOrder.reversed().first(where: {
            ticks[$0, default: 0] > 0
        }) else { break }
        ticks[category, default: 0] -= 1
        remaining += 1
    }
    return Dictionary(uniqueKeysWithValues: ActivityCategory.displayOrder.map {
        ($0, Double(ticks[$0, default: 0]) / 10)
    })
}
```

- [ ] **Step 6: Run focused then full unit gates**

Expected: allocation, reset isolation, reconciliation, and rounding tests pass;
then the complete `QuotaBarTests` suite passes.

- [ ] **Step 7: Commit checkpoint only if authorized**

```bash
git add NativeApp/QuotaBar/Activity/ActivityAttributionModels.swift \
  NativeApp/QuotaBar/Activity/ActivityAttributionEngine.swift \
  NativeApp/QuotaBarTests/Activity/ActivityAttributionEngineTests.swift \
  NativeApp/QuotaBar.xcodeproj
git commit -m "feat(activity): attribute quota deltas by purpose"
```

### Task 3: Aggregate-only SQLite persistence

**Files:**
- Modify: `NativeApp/QuotaBar/Persistence/HistoryStore.swift`
- Modify: `NativeApp/QuotaBarTests/Persistence/HistoryStoreTests.swift`

**Interfaces:**
- Consumes: `[ActivityAttributionSlice]`.
- Produces: `HistoryStore.replaceActivityAttribution(_:)`, `activityAttribution(provider:label:resetsAt:)`, `latestActivityAttributionEnd(provider:)`, `clearActivityAttribution()`, and pruning tied to `HistoryStore.retention`.

- [ ] **Step 1: Write failing persistence/privacy tests**

Add tests that create an in-memory store, replace two categories in one
interval, read them back, replace the same interval with a different category,
and assert the old category disappears. Also assert opt-out clearing removes
only activity rows, and pruning removes old activity rows without deleting
recent samples.

```swift
func testReplacingAnIntervalCannotDoubleCountOrLeaveOldCategory() async throws {
    let store = try HistoryStore(database: SQLiteDatabase(path: ":memory:"))
    try await store.replaceActivityAttribution([
        slice(category: .buildEdit, delta: 2),
        slice(category: .debugTest, delta: 1),
    ])
    try await store.replaceActivityAttribution([
        slice(category: .planDesign, delta: 3),
    ])

    let rows = try await store.activityAttribution(
        provider: .claude, label: "5h", resetsAt: reset)
    XCTAssertEqual(rows.map(\.category), [.planDesign])
    XCTAssertEqual(rows.map(\.quotaDelta), [3])
}
```

- [ ] **Step 2: Run `HistoryStoreTests` and verify RED**

Expected: compile failures for missing store methods.

- [ ] **Step 3: Extend the schema**

Append this table and index to `HistoryStore.schema` without changing existing
tables:

```sql
CREATE TABLE IF NOT EXISTS activity_attribution (
  interval_start REAL NOT NULL,
  interval_end REAL NOT NULL,
  provider TEXT NOT NULL,
  label TEXT NOT NULL,
  resets_at REAL NOT NULL DEFAULT 0,
  category TEXT NOT NULL,
  quota_delta REAL NOT NULL,
  confidence TEXT NOT NULL,
  PRIMARY KEY (
    interval_start, interval_end, provider, label, resets_at, category
  )
);

CREATE INDEX IF NOT EXISTS activity_by_window
  ON activity_attribution (provider, label, resets_at, interval_start);
```

- [ ] **Step 4: Implement transactional interval replacement**

Group slices by `(intervalStart, intervalEnd, window)`. Inside one database
transaction per call, delete every existing category for each exact interval,
then insert the newly computed rows. Bind only numbers and enum raw values.

```swift
func replaceActivityAttribution(_ slices: [ActivityAttributionSlice]) throws {
    let groups = Dictionary(grouping: slices) { slice in
        ActivityIntervalIdentity(start: slice.intervalStart,
            end: slice.intervalEnd, window: slice.window)
    }
    try database.transaction {
        for (identity, replacements) in groups {
            let reset = identity.window.resetsAt?.timeIntervalSince1970 ?? 0
            try database.run("""
                DELETE FROM activity_attribution
                 WHERE interval_start = ? AND interval_end = ?
                   AND provider = ? AND label = ? AND resets_at = ?
                """, identity.parameters)
            for slice in replacements where slice.quotaDelta.isFinite
                                            && slice.quotaDelta >= 0 {
                try database.run("""
                    INSERT INTO activity_attribution
                      (interval_start, interval_end, provider, label, resets_at,
                       category, quota_delta, confidence)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """, identity.parameters + [
                        .text(slice.category.rawValue),
                        .double(slice.quotaDelta),
                        .text(slice.confidence.rawValue),
                    ])
            }
        }
    }
}
```

Define the private identity and binding order explicitly:

```swift
private struct ActivityIntervalIdentity: Hashable {
    let start: Date
    let end: Date
    let window: ActivityWindowKey

    var parameters: [SQLiteValue] {
        [.double(start.timeIntervalSince1970),
         .double(end.timeIntervalSince1970),
         .text(window.provider.rawValue),
         .text(window.label),
         .double(window.resetsAt?.timeIntervalSince1970 ?? 0)]
    }
}
```

- [ ] **Step 5: Implement read, clear, and retention**

Decode unknown category/confidence raw values as Unclassified rather than
defaulting to a named activity. Add:

```swift
func clearActivityAttribution() throws {
    try database.execute("DELETE FROM activity_attribution")
}

func pruneActivityAttribution(olderThan cutoff: Date) throws {
    try database.run("DELETE FROM activity_attribution WHERE interval_end < ?",
                     [.double(cutoff.timeIntervalSince1970)])
}

func latestActivityAttributionEnd(provider: ProviderID) throws -> Date? {
    let values = try database.query("""
        SELECT MAX(interval_end) FROM activity_attribution WHERE provider = ?
        """, [.text(provider.rawValue)]) { row in row.double(0) }
    guard let epoch = values.first, epoch > 0 else { return nil }
    return Date(timeIntervalSince1970: epoch)
}
```

Call the activity prune beside `pruneSamples` from the coordinator task rather
than creating a second timer.

- [ ] **Step 6: Run focused and full unit tests**

Expected: existing databases migrate by `CREATE TABLE IF NOT EXISTS`; all
HistoryStore tests and full unit tests pass.

- [ ] **Step 7: Commit checkpoint only if authorized**

```bash
git add NativeApp/QuotaBar/Persistence/HistoryStore.swift \
  NativeApp/QuotaBarTests/Persistence/HistoryStoreTests.swift
git commit -m "feat(activity): persist aggregate quota attribution"
```

### Task 4: Bounded incremental evidence reader

**Files:**
- Create: `NativeApp/QuotaBar/Activity/ActivityEvidenceSource.swift`
- Create: `NativeApp/QuotaBarTests/Activity/ActivityEvidenceTailerTests.swift`

**Interfaces:**
- Produces: `ActivityEvidenceSource`, `ActivityEvidenceBatch`, `IncrementalActivityJSONLReader.read(_:)`, `reset()`.
- Consumers: Claude and Codex adapters in Tasks 5 and 6.

- [ ] **Step 1: Write failing tail-reader tests**

Test unchanged files are not reopened, appended complete lines are returned
once, a partial final line is returned only after its newline arrives, file
truncation restarts from zero, symbolic links are rejected, and reset forgets
offsets. The fixture line body may contain `sentinel-secret`; assert the reader
returns bytes only to its immediate parser and exposes no retained-content API.

- [ ] **Step 2: Run focused tests and verify RED**

Expected: missing protocol, batch, and reader types.

- [ ] **Step 3: Add safe source contracts**

```swift
struct ActivityEvidenceBatch: Equatable, Sendable {
    var segments: [ActivitySegmentEvidence] = []
    var filesOpened = 0
    var linesSkipped = 0
    var bytesRead = 0
    var succeeded = true
}

protocol ActivityEvidenceSource: Sendable {
    var provider: ProviderID { get }
    func scan(home: URL, since: Date) async -> ActivityEvidenceBatch
    func reset() async
}
```

- [ ] **Step 4: Implement incremental complete-line reading**

Use this actor shape. `read` returns only complete line bytes and retains no
decoded content:

```swift
actor IncrementalActivityJSONLReader {
    struct ReadResult: Sendable {
        let lines: [Data]
        let bytesRead: Int
        let opened: Bool
    }

    private var offsets: [String: UInt64] = [:]

    func read(_ url: URL, maximumBytes: Int) -> ReadResult {
        let keys: Set<URLResourceKey> = [
            .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize else {
            return ReadResult(lines: [], bytesRead: 0, opened: false)
        }
        let path = url.standardizedFileURL.path
        var offset = offsets[path] ?? 0
        if UInt64(size) < offset { offset = 0 }
        guard UInt64(size) > offset,
              let handle = try? FileHandle(forReadingFrom: url) else {
            offsets[path] = offset
            return ReadResult(lines: [], bytesRead: 0, opened: false)
        }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil else {
            return ReadResult(lines: [], bytesRead: 0, opened: true)
        }
        let allowed = min(maximumBytes, max(0, size - Int(offset)))
        let fresh = (try? handle.read(upToCount: allowed)) ?? Data()
        guard let newline = fresh.lastIndex(of: 0x0A) else {
            return ReadResult(lines: [], bytesRead: fresh.count, opened: true)
        }
        let complete = fresh[fresh.startIndex...newline]
        offsets[path] = offset + UInt64(complete.count)
        return ReadResult(
            lines: complete.split(separator: 0x0A,
                                  omittingEmptySubsequences: true).map(Data.init),
            bytesRead: fresh.count, opened: true)
    }

    func discardMissingFiles() {
        offsets = offsets.filter { FileManager.default.fileExists(atPath: $0.key) }
    }

    func reset() { offsets.removeAll(keepingCapacity: false) }
}
```

If the unread tail exceeds `maximumBytes`, mark the source batch unsuccessful
and leave the offset unchanged instead of skipping an unknown prefix. Tests
assert that the next refresh can recover after the file is rotated or truncated.

- [ ] **Step 5: Run focused and full unit tests**

Expected: all boundary tests pass without network or real home-directory reads.

- [ ] **Step 6: Commit checkpoint only if authorized**

```bash
git add NativeApp/QuotaBar/Activity/ActivityEvidenceSource.swift \
  NativeApp/QuotaBarTests/Activity/ActivityEvidenceTailerTests.swift \
  NativeApp/QuotaBar.xcodeproj
git commit -m "feat(activity): read session evidence within strict bounds"
```

### Task 5: Claude activity evidence adapter

**Files:**
- Create: `NativeApp/QuotaBar/Activity/ClaudeActivityEvidenceSource.swift`
- Create: `NativeApp/QuotaBarTests/Activity/ClaudeActivityEvidenceSourceTests.swift`
- Create: `NativeApp/QuotaBarTests/Fixtures/activity-home/.claude/projects/-fixture/claude.jsonl`

**Interfaces:**
- Consumes: `IncrementalActivityJSONLReader`, `ActivityClassifier`.
- Produces: `ClaudeActivityEvidenceSource.scan(home:since:)` safe segments.

- [ ] **Step 1: Write sanitized Claude parsing tests**

Fixtures must cover plain-string and text-block user prompts, assistant `usage`
metadata, safe tool names, injected `isMeta`, sidechain records, tool input/output
sentinel secrets, malformed JSON, and a segment that ends at the next real user
turn. Assert returned values contain only provider/times/category/confidence/
weight and that `String(describing: batch)` contains no sentinel, path, prompt,
response, command, or tool payload.

- [ ] **Step 2: Run focused tests and verify RED**

Expected: missing Claude source.

- [ ] **Step 3: Implement Claude segmentation**

Create an actor with `nonisolated let provider: ProviderID = .claude`, injected
reader/classifier, and a private pending map whose values contain only already
classified signals, timestamps, safe tool-name counts, and optional numeric
usage totals—never raw text.

```swift
actor ClaudeActivityEvidenceSource: ActivityEvidenceSource {
    nonisolated let provider: ProviderID = .claude
    private let reader: IncrementalActivityJSONLReader
    private let classifier: ActivityClassifier
    private var pending: [String: PendingSafeSegment] = [:]

    private struct PendingSafeSegment: Sendable {
        var startedAt: Date
        var lastObservedAt: Date
        var classification: ActivityClassification
        var usageWeight: Double?
    }

    init(reader: IncrementalActivityJSONLReader = .init(),
         classifier: ActivityClassifier = .init()) {
        self.reader = reader
        self.classifier = classifier
    }

    func reset() async {
        pending.removeAll(keepingCapacity: false)
        await reader.reset()
    }
}
```

Parse only:

- `type == "user"`, `isMeta != true`, `isSidechain != true`, and real message
  text starts a segment and invokes the classifier immediately;
- `type == "assistant"` may contribute `message.usage` numbers and
  `message.content[].name` only for `tool_use` blocks;
- tool input, output, and assistant text blocks are skipped without decoding
  their content into retained fields;
- the next real user turn closes the prior segment; the final observed segment
  closes provisionally at its last safe timestamp.

Within one scan call, hold the bounded prompt only in a local variable until the
segment closes or the call ends, then create the safe result:

```swift
let classification = classifier.classify(
    userText: String(userText.prefix(
        ActivityAttributionLimits.maximumUserTextCharacters)),
    toolNames: Array(toolNames.prefix(
        ActivityAttributionLimits.maximumToolNamesPerSegment)))
let safe = ActivitySegmentEvidence(
    provider: .claude, startedAt: startedAt,
    endedAt: max(startedAt, lastObservedAt),
    category: classification.category,
    confidence: classification.confidence,
    usageWeight: usageWeight.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
```

Set the local prompt variable to nil immediately afterward. If the segment stays
open across refreshes, retain only `PendingSafeSegment`; later numeric records
may update its weight/end time, but no raw prompt is kept.

Use the sum of non-negative `input_tokens`, `output_tokens`,
`cache_creation_input_tokens`, and `cache_read_input_tokens` as an optional
segment weight. Reject non-finite or absent totals as nil.

- [ ] **Step 4: Bound file discovery**

Enumerate `~/.claude/projects/**/*.jsonl`, reject symlinks, filter by modification
date ≥ `since`, sort newest first, and inspect at most
`ActivityAttributionLimits.candidateFilesPerSource`. Feed files through the
incremental reader and cap safe segments per file.

- [ ] **Step 5: Run focused privacy tests and full unit gate**

Expected: classifier categories are correct; no sentinel survives; existing
Context/Continuity tests remain green.

- [ ] **Step 6: Commit checkpoint only if authorized**

```bash
git add NativeApp/QuotaBar/Activity/ClaudeActivityEvidenceSource.swift \
  NativeApp/QuotaBarTests/Activity/ClaudeActivityEvidenceSourceTests.swift \
  NativeApp/QuotaBarTests/Fixtures/activity-home/.claude \
  NativeApp/QuotaBar.xcodeproj
git commit -m "feat(activity): classify bounded Claude sessions"
```

### Task 6: Codex activity evidence adapter

**Files:**
- Create: `NativeApp/QuotaBar/Activity/CodexActivityEvidenceSource.swift`
- Create: `NativeApp/QuotaBarTests/Activity/CodexActivityEvidenceSourceTests.swift`
- Create: `NativeApp/QuotaBarTests/Fixtures/activity-home/.codex/sessions/2026/08/05/rollout-fixture.jsonl`

**Interfaces:**
- Consumes: the same reader/classifier as Claude.
- Produces: `CodexActivityEvidenceSource.scan(home:since:)` safe segments.

- [ ] **Step 1: Write sanitized Codex parsing tests**

Cover `response_item` user messages with `input_text`, assistant message text
that must be ignored, function/tool-call names, `event_msg.token_count` numeric
usage metadata, system/developer instructions that must not start segments,
subagent/control records, malformed lines, and sentinel values in tool arguments
and command output. Assert the returned safe model cannot contain any sentinel.

- [ ] **Step 2: Run focused tests and verify RED**

Expected: missing Codex source.

- [ ] **Step 3: Implement Codex segmentation**

Use an actor with `nonisolated let provider: ProviderID = .codex`, injected
reader/classifier, and a private pending map containing this aggregate-safe
value only:

```swift
private struct PendingSafeSegment: Sendable {
    var startedAt: Date
    var lastObservedAt: Date
    var classification: ActivityClassification
    var usageWeight: Double?
}
```

Parse only:

- `type == "response_item"`, payload `type == "message"`, role `user`, and
  `input_text` blocks as real segment starts after filtering injected reminder
  prefixes already used by Continuity;
- `response_item` function/tool call `name` as a safe tool name, never its
  arguments or output;
- `event_msg` payload `type == "token_count"` numeric totals as optional usage
  weights and rate-limit metadata only as timing evidence;
- `turn_context.cwd`, vendor session IDs, environment context, assistant output
  text, reasoning, tool arguments, and command output are ignored.

Between incremental calls keep only the pending timestamps, classification, and
optional numeric weight shown above. `reset()` clears that map and awaits the
reader reset. No Codex prompt, cwd, rollout path, function arguments, output, or
session identifier may be a stored property.

- [ ] **Step 4: Bound rollout discovery**

Enumerate only `~/.codex/sessions/**/rollout-*.jsonl`, reject symlinks, filter by
modification date, inspect newest first, and cap candidates/bytes/segments with
the shared limits.

- [ ] **Step 5: Run focused privacy tests and full unit gate**

Also rerun existing `ProviderParserTests` and `CodexHandoffSessionSourceTests` to
prove the new opt-in reader does not change the quota or Continuity parsers.

- [ ] **Step 6: Commit checkpoint only if authorized**

```bash
git add NativeApp/QuotaBar/Activity/CodexActivityEvidenceSource.swift \
  NativeApp/QuotaBarTests/Activity/CodexActivityEvidenceSourceTests.swift \
  NativeApp/QuotaBarTests/Fixtures/activity-home/.codex \
  NativeApp/QuotaBar.xcodeproj
git commit -m "feat(activity): classify bounded Codex sessions"
```

### Task 7: Opt-in coordinator, setting, deletion, and refresh isolation

**Files:**
- Create: `NativeApp/QuotaBar/Activity/ActivityAttributionCoordinator.swift`
- Modify: `NativeApp/QuotaBar/Persistence/SettingsStore.swift`
- Modify: `NativeApp/QuotaBar/App/AppEnvironment.swift`
- Modify: `NativeApp/QuotaBar/Services/UsageCoordinator.swift`
- Create: `NativeApp/QuotaBarTests/Activity/ActivityAttributionCoordinatorTests.swift`
- Modify: `NativeApp/QuotaBarTests/Persistence/SettingsStoreTests.swift`
- Modify: `NativeApp/QuotaBarTests/Features/ContextWiringTests.swift`

**Interfaces:**
- Produces: `SettingsStore.activityBreakdownEnabled`, `ActivityAttributionCoordinator.ProviderState`, `providerStates`, `breakdown(provider:label:)`, `refresh(snapshots:now:)`, `setEnabled(_:snapshots:now:)`, and `AppEnvironment.setActivityBreakdownEnabled(_:)`.

- [ ] **Step 1: Inspect overlapping live diffs**

Run:

```bash
git status --short
git diff -- NativeApp/QuotaBar/Persistence/SettingsStore.swift
git diff -- NativeApp/QuotaBar/App/AppEnvironment.swift
git diff -- NativeApp/QuotaBar/Services/UsageCoordinator.swift
```

Record the Continuity relay blocks in the task notes and edit around them.

- [ ] **Step 2: Write failing consent and coordinator tests**

Prove all three consents default false and remain independent. With activity
off, fake evidence sources must receive zero scans. Turning it on scans
immediately against current snapshots. Turning it off calls `reset()` on every
source, clears SQLite attribution, publishes `.disabled`, and leaves raw usage
history, Context evidence, and Continuity receipts untouched. An unsuccessful
source batch must publish `.failed` for that provider without failing
`UsageCoordinator` or hiding successful providers.

- [ ] **Step 3: Add the separate preference**

Add key `activityBreakdownEnabled`, an off-by-default observable property, and no
implicit coupling:

```swift
var activityBreakdownEnabled: Bool {
    get { defaults.bool(forKey: Key.activityBreakdownEnabled) }
    set {
        guard newValue != activityBreakdownEnabled else { return }
        objectWillChange.send()
        defaults.set(newValue, forKey: Key.activityBreakdownEnabled)
    }
}
```

Deletion remains in the async coordinator/environment path, not the synchronous
settings setter.

- [ ] **Step 4: Implement the coordinator**

```swift
@MainActor
final class ActivityAttributionCoordinator: ObservableObject {
    enum ProviderState: Equatable {
        case disabled, scanning, ready, unsupported, failed
    }

    @Published private(set) var providerStates: [ProviderID: ProviderState] = [:]
    @Published private(set) var breakdowns: [ProviderID: [String: ActivityBreakdown]] = [:]

    private let sources: [any ActivityEvidenceSource]
    private let history: HistoryStore
    private let settings: SettingsStore
    private let engine = ActivityAttributionEngine()
    private let home: URL

    var lastScanSucceeded: Bool? {
        guard settings.activityBreakdownEnabled else { return nil }
        return !providerStates.values.contains(.failed)
    }

    func breakdown(provider: ProviderID, label: String) -> ActivityBreakdown? {
        breakdowns[provider]?[label]
    }

    func refresh(snapshots: [UsageSnapshot], now: Date) async {
        guard settings.activityBreakdownEnabled else {
            providerStates = Dictionary(uniqueKeysWithValues:
                snapshots.map { ($0.provider, .disabled) })
            return
        }
        let cutoff = now.addingTimeInterval(-HistoryStore.retention)
        let sourceByProvider = Dictionary(uniqueKeysWithValues:
            sources.map { ($0.provider, $0) })
        var next: [ProviderID: [String: ActivityBreakdown]] = [:]

        for snapshot in snapshots where snapshot.hasUsableUsage {
            let source = sourceByProvider[snapshot.provider]
            providerStates[snapshot.provider] = source == nil ? .unsupported : .scanning
            let lastEnd = try? await history.latestActivityAttributionEnd(
                provider: snapshot.provider)
            let scanSince = max(cutoff, lastEnd ?? cutoff)
            let batch = if let source {
                await source.scan(home: home, since: scanSince)
            } else {
                ActivityEvidenceBatch()
            }

            do {
                let samples = try await history.samples(
                    provider: snapshot.provider, since: cutoff)
                let all = engine.allocate(samples: samples, segments: batch.segments)
                let fresh = all.filter { slice in
                    guard let lastEnd else { return true }
                    return slice.intervalEnd > lastEnd
                }
                try await history.replaceActivityAttribution(fresh)

                for window in snapshot.windows {
                    let retained = try await history.activityAttribution(
                        provider: snapshot.provider, label: window.label,
                        resetsAt: window.resetsAt)
                    if let value = engine.reconcile(
                        snapshot: snapshot, label: window.label, slices: retained,
                        liveSegmentCount: batch.segments.count) {
                        next[snapshot.provider, default: [:]][window.label] = value
                    }
                }
                providerStates[snapshot.provider] = source == nil
                    ? .unsupported : (batch.succeeded ? .ready : .failed)
            } catch {
                providerStates[snapshot.provider] = .failed
            }
        }
        breakdowns = next
    }

    func setEnabled(_ enabled: Bool, snapshots: [UsageSnapshot], now: Date) async {
        settings.activityBreakdownEnabled = enabled
        if enabled {
            await refresh(snapshots: snapshots, now: now)
        } else {
            for source in sources { await source.reset() }
            try? await history.clearActivityAttribution()
            breakdowns = [:]
            providerStates = providerStates.mapValues { _ in .disabled }
        }
    }
}
```

Add an initializer that stores the injected dependencies and defaults sources
to `ClaudeActivityEvidenceSource()` and `CodexActivityEvidenceSource()`. Source
adapters return `succeeded = false` for bounded/read failures without placing
source content in an error string.

- [ ] **Step 5: Wire after usage history recording**

Construct the activity coordinator in `AppEnvironment` with the same injected
home/history/settings. In the existing `UsageCoordinator.observeRefreshes`
closure, keep all provider discovery and Continuity work, then call activity
refresh with `coordinator.snapshots`. Do not replace the observer or remove
relay notification logic.

In `UsageCoordinator.record`, beside the existing daily sample prune, call
`history.pruneActivityAttribution` with the same cutoff. Failure stays isolated.

- [ ] **Step 6: Run focused consent/coordinator tests and full unit gate**

Expected: Context and Continuity independence tests remain green, opt-out
deletion is verified, and usage refresh succeeds when activity scanning fails.

- [ ] **Step 7: Commit checkpoint only if authorized**

Stage only the files listed in this task after inspecting `git diff` for preserved
Continuity hunks. Commit message:

```bash
git commit -m "feat(activity): orchestrate opt-in attribution"
```

### Task 8: Presentation model and standalone Activity Breakdown card

**Files:**
- Create: `NativeApp/QuotaBar/Features/Dashboard/ActivityBreakdownPresentation.swift`
- Create: `NativeApp/QuotaBar/Features/Dashboard/ActivityBreakdownView.swift`
- Create: `NativeApp/QuotaBarTests/Features/ActivityBreakdownPresentationTests.swift`
- Create: `NativeApp/QuotaBarTests/Features/ActivityBreakdownViewTests.swift`

**Interfaces:**
- Consumes: `ActivityBreakdown?`, provider/window support, enabled/state flags.
- Produces: `ActivityBreakdownPresentation.make(...)` and `ActivityBreakdownView(presentation:onEnable:onSelectWindow:)`.

- [ ] **Step 1: Write failing presentation-state tests**

Assert exact states and copy for disabled, scanning, no usage, learning/full
Unclassified, data, unsupported Grok/Gemini, stale, approximate, and scan error.
Assert category display names, fixed order, quota text, share text, coverage text,
and accessibility labels. No view may recompute percentages.

```swift
func testDataRowsKeepFixedOrderAndExplainBothPercentages() throws {
    let value = ActivityBreakdownPresentation.make(
        provider: .claude, selectedLabel: "5h", enabled: true,
        providerState: .ready, snapshot: snapshot,
        breakdown: breakdown)
    XCTAssertEqual(value.rows.map(\.title), [
        "Build & edit", "Debug & test", "Plan & design",
        "Review & explain", "Research & explore", "Unclassified",
    ])
    XCTAssertEqual(value.rows[0].percentText, "4.2%")
    XCTAssertEqual(value.rows[0].shareText, "42% of use")
}
```

- [ ] **Step 2: Run focused tests and verify RED**

Expected: missing presentation and view types.

- [ ] **Step 3: Implement all copy in the presentation model**

Use a state enum with associated display models, fixed RGB colours per category,
window options derived from the snapshot's current windows, and these mandatory
phrases:

- `estimated from local session evidence`
- `Learning from local sessions`
- `QuotaBar will not guess from billing data alone.`
- `Activity evidence could not refresh`
- `No usage in this window yet`

The presentation marks total provenance separately from attribution provenance:
Gemini-style totals are approximate; all category allocations are estimated.

- [ ] **Step 4: Build the standalone card**

Use existing `DashboardCard`, `Palette`, `SettingsSegmented`-style selection,
and typography. Structure:

```swift
struct ActivityBreakdownView: View {
    let presentation: ActivityBreakdownPresentation
    var onEnable: () -> Void = {}
    var onSelectWindow: (String) -> Void = { _ in }

    var body: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 14) {
                header
                contentForState
            }
        }
        .accessibilityElement(children: .contain)
    }
}
```

The data body uses one `GeometryReader` only for proportional bar widths. Every
row always renders its numeric text; colour is not the only signal. Disable bar
animation under `accessibilityReduceMotion` and preserve visible focus.

- [ ] **Step 5: Render every state in tests**

Use the existing `NSHostingView` pattern. Assert rendering at widths matching the
dashboard minimum and standard fixture. Test that zero usage renders no fake
bars and that unsupported providers still render the full Unclassified value.

- [ ] **Step 6: Run focused and full unit gates**

Expected: all presentation/view tests pass without wiring into the dashboard.

- [ ] **Step 7: Commit checkpoint only if authorized**

```bash
git add NativeApp/QuotaBar/Features/Dashboard/ActivityBreakdownPresentation.swift \
  NativeApp/QuotaBar/Features/Dashboard/ActivityBreakdownView.swift \
  NativeApp/QuotaBarTests/Features/ActivityBreakdownPresentationTests.swift \
  NativeApp/QuotaBarTests/Features/ActivityBreakdownViewTests.swift \
  NativeApp/QuotaBar.xcodeproj
git commit -m "feat(activity): render provider usage breakdown"
```

### Task 9: Dashboard, Settings, fixture, and diagnostics integration

**Files:**
- Modify: `NativeApp/QuotaBar/Features/Dashboard/ProviderDetailView.swift`
- Modify: `NativeApp/QuotaBar/Features/Dashboard/DashboardView.swift`
- Modify: `NativeApp/QuotaBar/App/QuotaBarApp.swift`
- Modify: `NativeApp/QuotaBar/App/UIFixture.swift`
- Modify: `NativeApp/QuotaBar/Features/Settings/SettingsControls.swift`
- Modify: `NativeApp/QuotaBar/Features/Settings/SettingsView.swift`
- Modify: `NativeApp/QuotaBar/Services/DiagnosticsExporter.swift`
- Modify: corresponding feature/diagnostics tests.

**Interfaces:**
- Consumes: coordinator/presentation/view from Tasks 7–8.
- Produces: the approved card below History, separate Settings consent/delete UI, synthetic fixture, and aggregate-safe diagnostics.

- [ ] **Step 1: Re-inspect every overlapping diff**

Run `git diff --` separately for each existing file listed above. Preserve the
current onboarding launch fix, Continuity relay callbacks, Provider sign-in link,
provider-management logic, and fixture changes.

- [ ] **Step 2: Write failing integration tests**

Add tests that:

- `ProviderDetailView` renders History before Activity Breakdown;
- selecting a quota window invokes the callback with that exact label;
- disabled CTA invokes enable;
- `DashboardView` passes the selected provider's activity presentation;
- Settings has a distinct Activity pane/toggle and delete action;
- toggling Activity does not toggle Context or Continuity;
- diagnostics contains `activityBreakdownEnabled` and `activityLastScanSucceeded`
  only, with no categories, segment counts, usage percentages, prompt sentinels,
  or paths.

- [ ] **Step 3: Add a dedicated Settings pane**

Add `.activity` to `SettingsPane` between Context and Continuity, title
`Activity`, glyph `≋`, and a distinct existing-palette tile colour. Add
`@State activityBreakdownEnabled`, `onActivityBreakdownToggleChanged`, and
`onDeleteActivityHistory`. The pane text must name Claude and Codex, state that
classification is local/estimated, state that text is never stored or sent,
and say Grok/Gemini lack sufficient evidence.

The delete button appears only while enabled or stored rows exist; it calls the
environment path, never SQL directly from SwiftUI.

- [ ] **Step 4: Place the card directly below History**

Add inputs to `ProviderDetailView` with safe defaults for existing tests:

```swift
var activityPresentation: ActivityBreakdownPresentation?
var onEnableActivity: () -> Void = {}
var onSelectActivityWindow: (String) -> Void = { _ in }
```

Append `ActivityBreakdownView` immediately after `historyCard` in the outer
VStack, passing `activityPresentation ?? .disabled(provider: row.provider)`.
ProviderDetail does not calculate any row value.

Add a provider→presentation closure to `DashboardView`, following its existing
`seriesProvider` injection pattern. In `DashboardRoot`, observe the activity
coordinator so refreshes redraw immediately, keep selected window labels in
local view state per provider, and pass enable/window callbacks.

- [ ] **Step 5: Add a synthetic UI fixture**

Seed Claude 5-hour usage at 10% and aggregate rows exactly matching the approved
mockup: 4.2, 2.3, 1.5, 0.9, 0.6, 0.5. Never read the real home directory in a
fixture. Add a launch argument or extend an existing safe fixture so UI tests can
open Claude and assert the card below History.

- [ ] **Step 6: Extend diagnostics by inclusion**

Add only:

```swift
let activityBreakdownEnabled: Bool
let activityLastScanSucceeded: Bool?
```

Do not add category rows, quota totals, coverage, segment count, source paths, or
errors containing source content. Update `DiagnosticsExporter.makeReport` call
sites with the coordinator's success flag, defaulting nil for existing callers.

- [ ] **Step 7: Run focused integration tests and full unit gate**

Expected: dashboard/settings/diagnostics tests pass and existing Continuity,
onboarding, provider-management, and Context tests remain green.

- [ ] **Step 8: Visually verify the approved layout**

Launch the synthetic fixture, capture the provider page at minimum and standard
dashboard sizes, and confirm:

- Activity Breakdown is below History;
- rows add visibly to 10.0%;
- Unclassified is visible;
- 5-hour/Weekly selection is keyboard reachable;
- no clipping, horizontal scroll, focus loss, or console/runtime error;
- reduced motion disables bar interpolation.

- [ ] **Step 9: Commit checkpoint only if authorized**

Stage only this task's files after comparing the staged diff with the
preservation list. Commit message:

```bash
git commit -m "feat(activity): integrate provider breakdown and consent"
```

### Task 10: Privacy/trust documentation, live-format validation, and release gates

**Files:**
- Modify: `README.md`
- Modify: `docs/privacy.md`
- Modify: `docs/trust.md`
- Modify: `docs/support.md`
- Modify: `docs/provider-support.md`
- Modify: `CHANGELOG.md`
- Modify: `NativeApp/QuotaBarTests/Features/ReadmeSnapshotTests.swift`
- Modify: `NativeApp/QuotaBarTests/Context/DocumentationTests.swift`

**Interfaces:**
- Produces: truthful user documentation and completion evidence.

- [ ] **Step 1: Write failing documentation/privacy assertions**

Add source/documentation tests that require:

- Activity Breakdown described as local and estimated;
- separate consent named in privacy docs;
- exact Claude/Codex paths and fields;
- aggregate-only 14-day storage and deletion on opt-out;
- Grok/Gemini unsupported classification wording;
- no claim of exact per-task usage, productivity, or success;
- diagnostics exclusions and zero new outbound hosts.

- [ ] **Step 2: Update user-facing documentation**

Use only these defensible claims:

```text
See an estimated breakdown of what consumed your quota.
Claude and Codex activity classification runs locally after you opt in.
Conversation text is never stored or sent; only aggregate category percentages
are retained for up to 14 days.
```

Document the five named categories plus Unclassified, the selected-window sum
invariant, the unsupported-provider state, and deletion instructions. Add the
feature to the Unreleased changelog, not a released version.

- [ ] **Step 3: Add trust verification commands**

Document repository searches that prove:

- `ActivitySegmentEvidence` has no text/path/session fields;
- the SQLite table has aggregate columns only;
- `DiagnosticsExporter` has no category/percentage/segment fields;
- the activity directory contains no URLSession/network call;
- opt-out invokes both source reset and store clear.

- [ ] **Step 4: Validate real local formats without exposing content**

Run the existing sanitized fixtures first. If live Claude/Codex verification is
performed, print only counts, enum categories, timestamps rounded to the minute,
and whether optional numeric weights exist. Never print prompts, responses,
commands, paths, session IDs, tool arguments, or environment values. Record only
support/no-support conclusions in `docs/provider-support.md`.

- [ ] **Step 5: Run the full generated-project unit gate**

```bash
cd NativeApp
xcodegen generate
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' \
  -only-testing:QuotaBarTests CODE_SIGNING_ALLOWED=NO
```

Expected: all unit tests pass.

- [ ] **Step 6: Run the complete macOS test scheme**

```bash
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
```

Expected: unit and UI tests pass. If the known macOS Accessibility runner fails
before connecting, preserve the exact result and do not call the feature done.

- [ ] **Step 7: Run the Release build**

```bash
xcodebuild build -project QuotaBar.xcodeproj -scheme QuotaBar \
  -configuration Release -destination 'generic/platform=macOS' \
  CODE_SIGNING_ALLOWED=NO
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 8: Run final safety checks**

```bash
git diff --check
git status --short
git diff --name-only
git var GIT_AUTHOR_IDENT
```

Confirm the GitHub identity resolves to
`bbastia <biswajitbastia2@gmail.com>`, no unrelated file is staged, no secret or
fixture sentinel appears outside tests, and every acceptance criterion in the
design spec has evidence.

- [ ] **Step 9: Commit checkpoint only if authorized**

```bash
git add README.md docs/privacy.md docs/trust.md docs/support.md \
  docs/provider-support.md CHANGELOG.md \
  NativeApp/QuotaBarTests/Features/ReadmeSnapshotTests.swift
git commit -m "docs(activity): document local usage attribution"
```

## Final Completion Checklist

- [ ] Activity card sits directly below History on every provider detail page.
- [ ] Claude/Codex require separate opt-in; Grok/Gemini never receive guessed categories.
- [ ] Every displayed row set sums exactly to its selected provider/window total.
- [ ] All uncertain/pre-observation usage remains visibly Unclassified.
- [ ] Raw text, response text, commands, paths, tool payloads, and session IDs never persist or export.
- [ ] Turning the feature off deletes aggregates and clears scanner state.
- [ ] Existing user changes and Continuity relay work remain intact.
- [ ] Focused tests, full unit suite, complete scheme/UI suite, Release build, privacy searches, and visual checks are green.
- [ ] No commit, stage, push, merge, or deployment occurs without explicit user authorization.
