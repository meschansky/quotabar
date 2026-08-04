import XCTest
@testable import QuotaBar

/// The compact Overview card. Detailed simulation lives on the Planner; this
/// says only where to work now, what resets next, and what is not covered.
final class TodayPlanPresentationTests: XCTestCase {

    /// 2026-08-03 12:00 UTC — twelve hours left in the local day.
    private let now = Date(timeIntervalSince1970: 1_785_758_400)
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let english = Locale(identifier: "en_US_POSIX")

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar
    }

    private func snapshot(
        _ provider: ProviderID,
        _ windows: [(String, Double, TimeInterval?, Bool)]
    ) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            windows: windows.map {
                UsageWindow(label: $0.0, usedPercent: $0.1,
                            resetsAt: $0.2.map(now.addingTimeInterval),
                            approximate: $0.3)
            },
            status: .ok, fetchedAt: now)
    }

    private func advisor(
        _ rates: [ProviderID: [String: Double?]],
        taskSizes: [TaskSize: Double]? = [.quickFix: 0.5, .feature: 2, .longRun: 8]
    ) -> AdvisorSummary {
        var summary = AdvisorSummary()
        summary.rates = rates
        summary.taskSizes = taskSizes
        return summary
    }

    /// codex has 8 confirmed hours, claude 2.
    private var field: ([UsageSnapshot], AdvisorSummary) {
        ([snapshot(.codex, [("5h", 20, 5 * 3_600.0, false)]),
          snapshot(.claude, [("5h", 50, 3 * 3_600.0, false)])],
         advisor([.codex: ["5h": 10], .claude: ["5h": 25]]))
    }

    private func present(target: Double?,
                         _ snapshots: [UsageSnapshot],
                         _ advisor: AdvisorSummary) -> TodayPlanPresentation {
        let plan = DailyPlanEngine().plan(
            userTargetHours: target, snapshots: snapshots, forecasts: [:],
            advisor: advisor, now: now, calendar: calendar)
        return TodayPlanPresentation(plan: plan, now: now, locale: english,
                                     timeZone: utc)
    }

    // MARK: - Covered

    func testAFullyCoveredDayReadsAsCovered() {
        let (snapshots, rates) = field
        let presentation = present(target: 6, snapshots, rates)
        XCTAssertEqual(presentation.title, "Today's AI Work Plan")
        XCTAssertEqual(presentation.progressText, "6h of 6h covered")
        XCTAssertEqual(presentation.progressFraction, 1)
        XCTAssertEqual(presentation.recommendationText,
                       "Use Codex for the next 6h")
        XCTAssertNil(presentation.uncoveredText)
    }

    func testAPartiallyCoveredDaySaysHowMuchIsNotBacked() {
        let (snapshots, rates) = field
        let presentation = present(target: 12, snapshots, rates)
        XCTAssertEqual(presentation.progressText, "10h of 12h covered")
        XCTAssertEqual(presentation.progressFraction, 10.0 / 12.0,
                       accuracy: 0.0001)
        XCTAssertEqual(presentation.uncoveredText,
                       "About 2h is not covered by measurable capacity.")
    }

    func testAnUncoveredDaySaysSoWithoutInventingAProvider() {
        let presentation = present(target: 4, [], advisor([:]))
        XCTAssertEqual(presentation.progressText, "0h of 4h covered")
        XCTAssertEqual(presentation.progressFraction, 0)
        XCTAssertNil(presentation.recommendationText)
        XCTAssertEqual(presentation.uncoveredText,
                       "About 4h is not covered by measurable capacity.")
    }

    // MARK: - Resets and goal source

    func testTheNextResetIsNamedWithItsTime() {
        let (snapshots, rates) = field
        let presentation = present(target: 6, snapshots, rates)
        XCTAssertEqual(presentation.nextResetText, "Claude resets at 15:00")
    }

    func testALearnedGoalSaysItWasLearned() {
        let (snapshots, rates) = field
        let presentation = present(target: nil, snapshots, rates)
        XCTAssertEqual(presentation.goalSourceText,
                       "Goal from your typical session length")
    }

    /// A default must never be presented as something QuotaBar measured.
    func testAFallbackGoalIsDisclosedAsADefault() {
        let presentation = present(
            target: nil, [snapshot(.codex, [("5h", 20, 5 * 3_600.0, false)])],
            advisor([.codex: ["5h": 10]], taskSizes: nil))
        XCTAssertEqual(presentation.goalSourceText, "Default goal, not yet learned")
        XCTAssertTrue(presentation.isLearning)
    }

    func testAUserChosenGoalNeedsNoDisclosure() {
        let (snapshots, rates) = field
        XCTAssertNil(present(target: 6, snapshots, rates).goalSourceText)
    }

    // MARK: - Evidence

    func testBorrowedPaceCapacityIsMentionedSeparately() {
        let presentation = present(
            target: 12,
            [snapshot(.codex, [("5h", 20, 5 * 3_600.0, false)]),
             snapshot(.grok, [("week", 10, 5 * 86_400.0, false)])],
            advisor([.codex: ["5h": 10], .grok: ["week": nil]]))
        XCTAssertNotNil(presentation.estimatedText)
        XCTAssertTrue(presentation.estimatedText?.contains("borrowed pace") == true)
    }

    // MARK: - Accessibility

    func testTheCardReadsAsOneSentence() {
        let (snapshots, rates) = field
        let presentation = present(target: 12, snapshots, rates)
        XCTAssertEqual(
            presentation.accessibilityLabel,
            "Today's AI Work Plan. 10h of 12h covered. Use Codex for the next "
                + "8h. Claude resets at 15:00. About 2h is not covered by "
                + "measurable capacity.")
    }

    func testNothingTheCardSaysCallsItselfASchedule() {
        let (snapshots, rates) = field
        let presentation = present(target: 12, snapshots, rates)
        let text = [presentation.progressText,
                    presentation.recommendationText ?? "",
                    presentation.nextResetText ?? "",
                    presentation.uncoveredText ?? "",
                    presentation.accessibilityLabel]
        for banned in ["schedule", "calendar", "guaranteed", "best model"] {
            for sentence in text {
                XCTAssertFalse(sentence.lowercased().contains(banned),
                               "\"\(sentence)\" contains \"\(banned)\"")
            }
        }
    }
}
