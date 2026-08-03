import XCTest
@testable import LLMUsage

final class MenuBarPresentationTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_715_200)

    private func snapshot(_ provider: ProviderID, _ percent: Double,
                          label: String = "5h", status: ProviderStatus = .ok,
                          detail: String = "", approximate: Bool = false,
                          resetsIn: TimeInterval? = 3_600) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            windows: status == .ok || status == .stale
                ? [UsageWindow(label: label, usedPercent: percent,
                               resetsAt: resetsIn.map { now.addingTimeInterval($0) },
                               approximate: approximate)]
                : [],
            status: status, detail: detail, fetchedAt: now)
    }

    private func forecast(_ label: String = "5h",
                          state: ForecastState) -> UsageForecast {
        UsageForecast(label: label, usedPercent: 90, rate: 30, resetsAt: nil,
                      state: state, emptyIn: nil, resetIn: nil, sparePercent: nil,
                      leadTime: nil, safeRate: nil)
    }

    // MARK: - Title

    func testTheWorstActiveWindowIsWhatIsShown() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.claude, 41), snapshot(.codex, 77), snapshot(.grok, 12),
        ], now: now)
        XCTAssertEqual(presentation.title, "77%")
    }

    func testAWindowOnADisconnectedProviderIsNotCounted() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.claude, 41),
            snapshot(.codex, 0, status: .notConnected, detail: "codex CLI not found"),
        ], now: now)
        XCTAssertEqual(presentation.title, "41%")
    }

    func testColourFollowsTheReferenceThresholds() {
        XCTAssertEqual(MenuBarPresentation(snapshots: [snapshot(.claude, 59.4)],
                                           now: now).tint, .calm)
        XCTAssertEqual(MenuBarPresentation(snapshots: [snapshot(.claude, 60)],
                                           now: now).tint, .caution)
        XCTAssertEqual(MenuBarPresentation(snapshots: [snapshot(.claude, 85)],
                                           now: now).tint, .caution)
        XCTAssertEqual(MenuBarPresentation(snapshots: [snapshot(.claude, 85.1)],
                                           now: now).tint, .critical)
    }

    func testAnUnsafeForecastTurnsTheTitleCriticalEvenAtLowUsage() {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.claude, 30)],
            forecasts: [.claude: [forecast(state: .unsafe)]], now: now)
        XCTAssertEqual(presentation.tint, .critical)
        XCTAssertTrue(presentation.showsWarning)
        XCTAssertTrue(presentation.accessibilityLabel.contains("running out"))
    }

    func testEveryProviderFailingShowsAnEmDashRatherThanZero() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.claude, 0, status: .error, detail: "re-login: open Claude Code"),
            snapshot(.codex, 0, status: .notConnected, detail: "codex CLI not found"),
        ], now: now)
        XCTAssertEqual(presentation.title, "—")
        XCTAssertEqual(presentation.tint, .unavailable)
        XCTAssertEqual(presentation.accessibilityLabel, "LLM Usage, no data")
        XCTAssertFalse(presentation.showsWarning)
    }

    func testTheTitleIsAlwaysLabelledForVoiceOver() {
        let presentation = MenuBarPresentation(snapshots: [snapshot(.claude, 41)],
                                               now: now)
        XCTAssertEqual(presentation.accessibilityLabel,
                       "LLM Usage, 41 percent used")
    }

    // MARK: - Rows

    func testRowsKeepAStableOrderRegardlessOfInputOrder() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.gemini, 5), snapshot(.grok, 5),
            snapshot(.codex, 5), snapshot(.claude, 5),
        ], now: now)
        XCTAssertEqual(presentation.rows.map(\.provider), ProviderID.allCases)
        XCTAssertEqual(presentation.rows.map(\.name),
                       ["Claude", "Codex", "Grok", "Gemini"])
    }

    func testStaleRowsCarryTheirAgeExplicitly() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.claude, 55, status: .stale, detail: "stale 12m"),
        ], now: now)
        XCTAssertEqual(presentation.rows.first?.status, .stale)
        XCTAssertEqual(presentation.rows.first?.detail, "stale 12m")
    }

    func testApproximateWindowsSaySoInTheNumberItself() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.gemini, 30, label: "~day", approximate: true),
        ], now: now)
        let window = presentation.rows.first?.windows.first
        XCTAssertEqual(window?.percentText, "~30%")
        XCTAssertTrue(window?.approximate ?? false)
    }

    func testAnExactWindowHasNoApproximationMarker() {
        let presentation = MenuBarPresentation(snapshots: [snapshot(.claude, 30)],
                                               now: now)
        XCTAssertEqual(presentation.rows.first?.windows.first?.percentText, "30%")
    }

    func testAnUnavailableRowShowsItsReasonAndNoWindows() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.codex, 0, status: .notConnected, detail: "codex CLI not found"),
        ], now: now)
        let row = try? XCTUnwrap(presentation.rows.first)
        XCTAssertTrue(row?.isUnavailable ?? false)
        XCTAssertEqual(row?.detail, "codex CLI not found")
    }

    func testCountdownsAreHumanReadableAndNeverNegative() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.claude, 40, resetsIn: 5_400),
        ], now: now)
        XCTAssertEqual(presentation.rows.first?.windows.first?.countdown(at: now),
                       "resets in 1h 30m")

        let past = MenuBarPresentation(snapshots: [snapshot(.claude, 40, resetsIn: -60)],
                                       now: now)
        XCTAssertEqual(past.rows.first?.windows.first?.countdown(at: now), "resetting")

        let never = MenuBarPresentation(snapshots: [snapshot(.claude, 40, resetsIn: nil)],
                                        now: now)
        XCTAssertNil(never.rows.first?.windows.first?.countdown(at: now))
    }

    // MARK: - Advisor

    private func advisor(withSizes: Bool) -> AdvisorSummary {
        var summary = AdvisorSummary()
        summary.ranked = [
            RankedProvider(provider: .codex, capacityHours: 9.5,
                           approximate: false, estimated: true),
            RankedProvider(provider: .grok, capacityHours: 6,
                           approximate: false, estimated: false),
        ]
        if withSizes {
            summary.taskSizes = [.quickFix: 1, .feature: 2.5, .longRun: 5]
            summary.readiness = [.codex: [.quickFix: .ready, .feature: .ready,
                                          .longRun: .notReady]]
        }
        return summary
    }

    func testRecommendationAndReadinessAreHiddenWhileStillLearning() {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.codex, 20)],
            advisor: AdvisorSummary(), now: now)
        XCTAssertNil(presentation.recommendation)
        XCTAssertNil(presentation.readinessSummary)
        XCTAssertTrue(presentation.isLearning)
    }

    func testReadinessIsWithheldUntilTaskSizesAreLearnedEvenIfRankingExists() {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.codex, 20)],
            advisor: advisor(withSizes: false), now: now)
        XCTAssertNotNil(presentation.recommendation, "ranking needs no task sizes")
        XCTAssertNil(presentation.readinessSummary)
        XCTAssertTrue(presentation.isLearning)
    }

    func testRecommendationNamesTheFallbackAndDisclosesEstimates() {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.codex, 20)],
            advisor: advisor(withSizes: true), now: now)
        let recommendation = try? XCTUnwrap(presentation.recommendation)
        XCTAssertEqual(recommendation?.provider, .codex)
        XCTAssertEqual(recommendation?.fallback, .grok)
        XCTAssertEqual(recommendation?.summary,
                       "Use Codex now (≈9h 30m) (est.) · fallback Grok (≈6h)")
        XCTAssertFalse(presentation.isLearning)
    }

    func testReadinessSummaryMarksEachTaskSize() {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.codex, 20)],
            advisor: advisor(withSizes: true), now: now)
        XCTAssertEqual(presentation.readinessSummary,
                       "Ready for: quick fix ✓ · feature ✓ · long run ✗")
    }

    func testCapacityFormatting() {
        typealias Recommendation = MenuBarPresentation.Recommendation
        XCTAssertEqual(Recommendation.hours(0.5), "30m")
        XCTAssertEqual(Recommendation.hours(1), "1h")
        XCTAssertEqual(Recommendation.hours(9.5), "9h 30m")
        XCTAssertEqual(Recommendation.hours(200), "8d+")
    }

    func testAnApproximateRecommendationSaysSo() {
        var summary = AdvisorSummary()
        summary.ranked = [RankedProvider(provider: .gemini, capacityHours: 11,
                                         approximate: true, estimated: true)]
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.gemini, 20, label: "~day", approximate: true),
        ], advisor: summary, now: now)
        XCTAssertEqual(presentation.recommendation?.summary,
                       "Use Gemini now (≈11h) (approx, est.)")
    }
}
