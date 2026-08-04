import XCTest
@testable import QuotaBar

/// "What can I actually get done today?" — allocated from confirmed capacity
/// only, with everything it cannot confirm reported separately.
final class DailyPlanEngineTests: XCTestCase {

    /// 2026-08-03 12:00 UTC, so exactly 12 hours remain in the local day.
    private let now = Date(timeIntervalSince1970: 1_785_758_400)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
    private let engine = DailyPlanEngine()

    private func snapshot(
        _ provider: ProviderID,
        _ windows: [(String, Double, TimeInterval?, Bool)],
        status: ProviderStatus = .ok
    ) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            windows: windows.map {
                UsageWindow(label: $0.0, usedPercent: $0.1,
                            resetsAt: $0.2.map(now.addingTimeInterval),
                            approximate: $0.3)
            },
            status: status, fetchedAt: now)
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

    private func plan(target: Double?,
                      _ snapshots: [UsageSnapshot],
                      _ advisor: AdvisorSummary,
                      forecasts: [ProviderID: [UsageForecast]] = [:]) -> DailyPlan {
        engine.plan(userTargetHours: target, snapshots: snapshots,
                    forecasts: forecasts, advisor: advisor, now: now,
                    calendar: calendar)
    }

    /// codex 8h confirmed, claude 2h confirmed, grok estimated, gemini inferred.
    private var field: ([UsageSnapshot], AdvisorSummary) {
        ([snapshot(.codex, [("5h", 20, 5 * 3_600.0, false)]),
          snapshot(.claude, [("5h", 50, 3 * 3_600.0, false)]),
          snapshot(.grok, [("week", 10, 5 * 86_400.0, false)]),
          snapshot(.gemini, [("~day", 5, 9 * 3_600.0, true)])],
         advisor([.codex: ["5h": 10], .claude: ["5h": 25],
                  .grok: ["week": nil], .gemini: ["~day": 1]]))
    }

    // MARK: - The goal

    func testAUserGoalWins() {
        let (snapshots, rates) = field
        let outcome = plan(target: 5, snapshots, rates)
        XCTAssertEqual(outcome.targetHours, 5)
        XCTAssertEqual(outcome.targetSource, .user)
    }

    /// The p50 of measured session durations is the "median feature session".
    func testWithoutAGoalTheLearnedFeatureDurationIsUsed() {
        let (snapshots, rates) = field
        let outcome = plan(target: nil, snapshots, rates)
        XCTAssertEqual(outcome.targetHours, 2)
        XCTAssertEqual(outcome.targetSource, .learned)
    }

    func testWithNothingLearnedTheGoalFallsBackToTwoHours() {
        let (snapshots, _) = field
        let outcome = plan(target: nil, snapshots,
                           advisor([.codex: ["5h": 10]], taskSizes: nil))
        XCTAssertEqual(outcome.targetHours, 2)
        XCTAssertEqual(outcome.targetSource, .fallback)
        XCTAssertTrue(outcome.isLearning)
    }

    // MARK: - Allocation

    func testASingleProviderCoversTheGoalWithoutSwitching() {
        let (snapshots, rates) = field
        let outcome = plan(target: 6, snapshots, rates)
        XCTAssertEqual(outcome.allocations.map(\.provider), [.codex])
        XCTAssertEqual(outcome.allocations.first?.hours, 6)
        XCTAssertEqual(outcome.coveredHours, 6)
        XCTAssertEqual(outcome.unmetHours, 0)
        XCTAssertEqual(outcome.recommendedNow, .codex)
    }

    func testASecondProviderIsAddedOnlyOnceTheFirstIsExhausted() {
        let (snapshots, rates) = field
        let outcome = plan(target: 10, snapshots, rates)
        XCTAssertEqual(outcome.allocations.map(\.provider), [.codex, .claude])
        XCTAssertEqual(outcome.allocations.map(\.hours), [8, 2])
        XCTAssertEqual(outcome.coveredHours, 10)
    }

    func testWhatCannotBeCoveredIsStatedRatherThanRoundedAway() {
        let (snapshots, rates) = field
        let outcome = plan(target: 12, snapshots, rates)
        XCTAssertEqual(outcome.coveredHours, 10)
        XCTAssertEqual(outcome.unmetHours, 2)
    }

    /// A plan for today cannot spend tomorrow.
    func testAllocationIsCappedByTheHoursLeftInTheLocalDay() {
        let lateAfternoon = Date(timeIntervalSince1970: 1_785_772_800) // 16:00
        let (snapshots, rates) = field
        let outcome = engine.plan(userTargetHours: 12, snapshots: snapshots,
                                  forecasts: [:], advisor: rates,
                                  now: lateAfternoon, calendar: calendar)
        XCTAssertEqual(outcome.coveredHours, 8, "only 8 hours of day remain")
        XCTAssertEqual(outcome.unmetHours, 4)
    }

    /// A provider's capacity is its tightest window, never the sum of them.
    func testTwoWindowsOnOneProviderAreNotCountedTwice() {
        let outcome = plan(
            target: 12,
            [snapshot(.claude, [("5h", 50, 3 * 3_600.0, false),
                                ("week", 60, 5 * 86_400.0, false)])],
            advisor([.claude: ["5h": 25, "week": 10]]))
        // 5h gives 2h, week gives 4h — the tightest, 2h, is the truth.
        XCTAssertEqual(outcome.coveredHours, 2)
        XCTAssertEqual(outcome.allocations.map(\.hours), [2])
    }

    // MARK: - Evidence separation

    func testEstimatedCapacityIsReportedApartFromWhatIsConfirmed() {
        let (snapshots, rates) = field
        let outcome = plan(target: 20, snapshots, rates)
        XCTAssertEqual(outcome.coveredHours, 10, "confirmed only")
        XCTAssertTrue(outcome.estimatedOnlyHours > 0)
        XCTAssertFalse(outcome.allocations.contains { $0.provider == .grok })
    }

    /// An inferred quota cannot back a plan, and is not offered as one.
    func testAnApproximateProviderContributesNothingAtAll() {
        let outcome = plan(target: 8,
                           [snapshot(.gemini, [("~day", 5, 9 * 3_600.0, true)])],
                           advisor([.gemini: ["~day": 1]]))
        XCTAssertEqual(outcome.coveredHours, 0)
        XCTAssertEqual(outcome.estimatedOnlyHours, 0)
        XCTAssertEqual(outcome.unmetHours, 8)
        XCTAssertTrue(outcome.allocations.isEmpty)
    }

    func testNoProvidersMeansNoPlanAndNoPretence() {
        let outcome = plan(target: 4, [], advisor([:]))
        XCTAssertTrue(outcome.allocations.isEmpty)
        XCTAssertNil(outcome.recommendedNow)
        XCTAssertEqual(outcome.coveredHours, 0)
        XCTAssertEqual(outcome.unmetHours, 4)
    }

    // MARK: - Resets and risk

    func testResetsInTheRestOfTheDayAreListedInOrder() {
        let (snapshots, rates) = field
        let outcome = plan(target: 6, snapshots, rates)
        XCTAssertEqual(outcome.upcomingResets.map(\.provider),
                       [.claude, .codex, .gemini])
        XCTAssertEqual(outcome.upcomingResets.first?.at,
                       now.addingTimeInterval(3 * 3_600.0))
    }

    func testAResetBeyondTodayIsNotTodaysBusiness() {
        let (snapshots, rates) = field
        let outcome = plan(target: 6, snapshots, rates)
        XCTAssertFalse(outcome.upcomingResets.contains { $0.provider == .grok })
    }

    func testAProviderForecastToRunDryIsFlagged() {
        let (snapshots, rates) = field
        let unsafe = UsageForecast(label: "5h", usedPercent: 50, rate: 25,
                                   resetsAt: now.addingTimeInterval(3 * 3_600.0),
                                   state: .unsafe, emptyIn: 600, resetIn: 10_800,
                                   sparePercent: nil, leadTime: 600, safeRate: 5)
        let outcome = plan(target: 6, snapshots, rates,
                           forecasts: [.claude: [unsafe]])
        XCTAssertEqual(outcome.atRiskProviders, [.claude])
    }

    // MARK: - Wording

    func testThePlanExplainsItselfWithoutCallingItselfASchedule() {
        let (snapshots, rates) = field
        let outcome = plan(target: 12, snapshots, rates)
        let text = outcome.explanation.joined(separator: " ")
        XCTAssertTrue(text.contains("Codex"))
        XCTAssertTrue(text.contains("not covered"))
        for banned in ["schedule", "calendar", "guaranteed", "best model"] {
            XCTAssertFalse(text.lowercased().contains(banned),
                           "\"\(text)\" contains \"\(banned)\"")
        }
    }
}
