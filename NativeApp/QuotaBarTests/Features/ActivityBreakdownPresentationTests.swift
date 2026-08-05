import XCTest
@testable import QuotaBar

/// Every string, state, colour and accessibility label the Activity Breakdown
/// card shows. The view performs no arithmetic, so the invariants live here.
final class ActivityBreakdownPresentationTests: XCTestCase {

    private let now = ISO8601.date(from: "2026-08-05T12:00:00Z")!

    private func snapshot(_ provider: ProviderID = .claude,
                          windows: [(String, Double, Bool)] = [("5h", 10, false)],
                          status: ProviderStatus = .ok) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            windows: windows.map {
                UsageWindow(label: $0.0, usedPercent: $0.1,
                            resetsAt: now.addingTimeInterval(3_600), approximate: $0.2)
            },
            status: status, fetchedAt: now)
    }

    /// The approved mockup: 4.2 / 2.3 / 1.5 / 0.9 / 0.6 / 0.5 of a 10.0% total.
    private func breakdown(_ provider: ProviderID = .claude, label: String = "5h",
                           total: Double = 10,
                           values: [ActivityCategory: Double] = [
                            .buildEdit: 4.2, .debugTest: 2.3, .planDesign: 1.5,
                            .reviewExplain: 0.9, .researchExplore: 0.6,
                            .unclassified: 0.5,
                           ],
                           approximate: Bool = false,
                           coverage: Double? = 0.95,
                           segments: Int? = 12) -> ActivityBreakdown {
        ActivityBreakdown(
            window: ActivityWindowKey(provider: provider, label: label,
                                      resetsAt: now.addingTimeInterval(3_600)),
            totalPercent: total,
            approximateTotal: approximate,
            rows: ActivityCategory.displayOrder.map { category in
                let percent = values[category] ?? 0
                return ActivityBreakdownRow(
                    category: category, percent: percent,
                    shareOfUsage: total > 0 ? percent / total : 0,
                    confidence: percent > 0 ? .medium : .unclassified)
            },
            classifiedCoverage: coverage,
            liveSegmentCount: segments,
            reconciledDown: false)
    }

    private func make(provider: ProviderID = .claude, selectedLabel: String? = "5h",
                      enabled: Bool = true,
                      providerState: ActivityAttributionCoordinator.ProviderState = .ready,
                      snapshot: UsageSnapshot? = nil,
                      breakdown: ActivityBreakdown? = nil)
        -> ActivityBreakdownPresentation {
        ActivityBreakdownPresentation.make(
            provider: provider, selectedLabel: selectedLabel, enabled: enabled,
            providerState: providerState,
            snapshot: snapshot ?? self.snapshot(provider),
            breakdown: breakdown)
    }

    // MARK: - Data state

    func testDataRowsKeepFixedOrderAndExplainBothPercentages() throws {
        let value = make(breakdown: breakdown())

        XCTAssertEqual(value.state, .data)
        XCTAssertEqual(value.title, "Activity breakdown")
        XCTAssertEqual(value.rows.map(\.title), [
            "Build & edit", "Debug & test", "Plan & design",
            "Review & explain", "Research & explore", "Unclassified",
        ])
        XCTAssertEqual(value.rows[0].percentText, "4.2%")
        XCTAssertEqual(value.rows[0].shareText, "42% of use")
        XCTAssertEqual(value.rows[5].percentText, "0.5%")
        XCTAssertEqual(value.totalText, "10.0% used")
        XCTAssertTrue(value.subtitle.contains("estimated from local session evidence"),
                      "got \(value.subtitle)")
        XCTAssertTrue(value.subtitle.contains("Current 5-hour window"),
                      "a quota window is not a calendar day; got \(value.subtitle)")
    }

    func testDisplayedRowsAddUpToTheDisplayedTotal() throws {
        let value = make(breakdown: breakdown())

        let sum = value.rows.reduce(0.0) { $0 + $1.percent }
        XCTAssertEqual(sum, 10, accuracy: 0.0001)
        XCTAssertTrue(value.sumCheckAccessibilityLabel?
            .contains("add up to 10.0% used") == true,
            "got \(value.sumCheckAccessibilityLabel ?? "nil")")
    }

    func testCoverageAndSegmentCountAreStatedOnlyWhenPresent() {
        let withCounts = make(breakdown: breakdown())
        XCTAssertEqual(withCounts.coverageText, "95% classified")
        XCTAssertEqual(withCounts.segmentCountText, "12 segments")

        let withoutCounts = make(breakdown: breakdown(coverage: nil, segments: 0))
        XCTAssertNil(withoutCounts.coverageText)
        XCTAssertNil(withoutCounts.segmentCountText,
                     "a zero segment count is noise, not information")
    }

    func testEveryRowCarriesCategoryQuotaAndShareInItsAccessibilityLabel() throws {
        let value = make(breakdown: breakdown())

        XCTAssertEqual(value.rows[0].accessibilityLabel,
                       "Build & edit, 4.2% of quota, 42% of use, estimated")
        XCTAssertEqual(value.rows[5].accessibilityLabel,
                       "Unclassified, 0.5% of quota, 5% of use, estimated")
    }

    func testWindowOptionsComeFromTheSnapshotAndMarkTheSelection() {
        let value = make(selectedLabel: "week",
                         snapshot: snapshot(windows: [("5h", 10, false),
                                                      ("week", 40, false)]),
                         breakdown: breakdown(label: "week", total: 40))

        XCTAssertEqual(value.windowOptions.map(\.label), ["5h", "week"])
        XCTAssertEqual(value.windowOptions.map(\.title),
                       ["Current 5-hour window", "Current weekly window"])
        XCTAssertEqual(value.selectedLabel, "week")
        XCTAssertEqual(value.totalText, "40.0% used")
    }

    // MARK: - Non-data states

    func testDisabledStateExplainsThePrivacyBoundaryAndOffersTheOptIn() {
        let value = make(enabled: false, providerState: .disabled, breakdown: nil)

        XCTAssertEqual(value.state, .disabled)
        XCTAssertEqual(value.actionTitle, "Enable Activity Breakdown")
        XCTAssertTrue(value.rows.isEmpty, "no bars may be drawn before consent")
        XCTAssertTrue(value.noteText.contains("Claude and Codex"), value.noteText)
        XCTAssertTrue(value.noteText.contains("never stored or sent"), value.noteText)
        XCTAssertNil(value.totalText)
    }

    func testScanningStateKeepsTheCardWithoutFabricatingRows() {
        let value = make(providerState: .scanning, breakdown: nil)

        XCTAssertEqual(value.state, .scanning)
        XCTAssertTrue(value.rows.isEmpty)
        XCTAssertEqual(value.noteText, "Reading local session evidence…")
    }

    func testNoUsageStateSaysSoRatherThanDrawingZeroBars() {
        let value = make(snapshot: snapshot(windows: [("5h", 0, false)]),
                         breakdown: breakdown(total: 0, values: [:], coverage: nil,
                                              segments: 0))

        XCTAssertEqual(value.state, .noUsage)
        XCTAssertTrue(value.rows.isEmpty)
        XCTAssertEqual(value.noteText, "No usage in this window yet")
    }

    func testLearningStateShowsTheTotalAndItsUnclassifiedRemainder() throws {
        let value = make(breakdown: breakdown(values: [.unclassified: 10],
                                              coverage: 0, segments: 0))

        XCTAssertEqual(value.state, .data)
        XCTAssertTrue(value.isLearning)
        XCTAssertEqual(value.noteText, "Learning from local sessions")
        XCTAssertEqual(value.rows.count, ActivityCategory.displayOrder.count)
        XCTAssertEqual(value.rows.last?.percentText, "10.0%")
    }

    func testUnsupportedProviderIsFullyUnclassifiedAndRefusesToGuess() throws {
        let value = make(provider: .grok, providerState: .unsupported,
                         snapshot: snapshot(.grok, windows: [("5h", 7, false)]),
                         breakdown: breakdown(.grok, total: 7,
                                              values: [.unclassified: 7],
                                              coverage: 0, segments: nil))

        XCTAssertEqual(value.state, .unsupported)
        XCTAssertEqual(value.totalText, "7.0% used")
        XCTAssertEqual(value.rows.last?.percentText, "7.0%")
        XCTAssertTrue(value.noteText.contains(
            "Not enough local evidence to classify Grok activity."), value.noteText)
        XCTAssertTrue(value.noteText.contains(
            "QuotaBar will not guess from billing data alone."), value.noteText)
        XCTAssertNil(value.segmentCountText)
    }

    func testScanErrorKeepsTheLastSafeAggregate() throws {
        let value = make(providerState: .failed, breakdown: breakdown())

        XCTAssertEqual(value.state, .failed)
        XCTAssertEqual(value.rows.count, ActivityCategory.displayOrder.count)
        XCTAssertEqual(value.rows[0].percentText, "4.2%")
        XCTAssertTrue(value.noteText.contains("Activity evidence could not refresh"),
                      value.noteText)
    }

    func testApproximateTotalIsMarkedSeparatelyFromEstimatedAttribution() throws {
        let value = make(provider: .gemini, selectedLabel: "~day",
                         providerState: .unsupported,
                         snapshot: snapshot(.gemini, windows: [("~day", 41, true)]),
                         breakdown: breakdown(.gemini, label: "~day", total: 41,
                                              values: [.unclassified: 41],
                                              approximate: true, coverage: 0,
                                              segments: nil))

        XCTAssertEqual(value.totalText, "~41.0% used")
        XCTAssertTrue(value.totalAccessibilityLabel?.contains("approximate") == true,
                      "got \(value.totalAccessibilityLabel ?? "nil")")
        XCTAssertTrue(value.subtitle.contains("estimated from local session evidence"),
                      "attribution stays estimated even on an approximate total")
    }

    func testStaleUsageCarriesItsProvenanceIntoTheCard() throws {
        let value = make(snapshot: snapshot(status: .stale), breakdown: breakdown())

        XCTAssertTrue(value.isStale)
        XCTAssertTrue(value.noteText.contains("Stale usage"), value.noteText)
        XCTAssertEqual(value.rows[0].percentText, "4.2%",
                       "a stale total keeps its last attribution rather than blanking")
    }

    func testDefaultDisabledPresentationIsSafeForAProviderWithNoData() {
        let value = ActivityBreakdownPresentation.disabled(provider: .codex)

        XCTAssertEqual(value.state, .disabled)
        XCTAssertEqual(value.provider, .codex)
        XCTAssertTrue(value.rows.isEmpty)
        XCTAssertNil(value.totalText)
        XCTAssertEqual(value.actionTitle, "Enable Activity Breakdown")
    }

    // MARK: - Privacy

    func testNoPresentationFieldCanCarrySourceContent() {
        let value = make(breakdown: breakdown())
        let rendered = String(describing: value)

        for forbidden in ["SENTINEL", "/Users/", ".jsonl", "session_id", "sessionId"] {
            XCTAssertFalse(rendered.contains(forbidden))
        }
    }
}
