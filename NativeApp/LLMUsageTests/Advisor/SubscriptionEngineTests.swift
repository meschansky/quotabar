import XCTest
@testable import LLMUsage

final class SubscriptionEngineTests: XCTestCase {

    private let engine = SubscriptionEngine()

    func testConstantsMatchTheReference() {
        XCTAssertEqual(SubscriptionEngine.periodCap, 60)
        XCTAssertEqual(SubscriptionEngine.periodMatch, 300)
        XCTAssertEqual(SubscriptionEngine.minimumPeriods, 2)
        XCTAssertEqual(SubscriptionEngine.cancelPercent, 10)
        XCTAssertEqual(SubscriptionEngine.downgradePercent, 40)
        XCTAssertEqual(SubscriptionEngine.upgradePercent, 95)
        XCTAssertEqual(SubscriptionEngine.billingLabels, ["week", "opus", "~day", "5h"])
    }

    // MARK: - Golden parity

    func testVerdictsMatchTheReference() throws {
        for testCase in try loadAdvisorCases().verdict {
            XCTAssertEqual(engine.verdict(peaks: testCase.peaks), testCase.expected,
                           testCase.name)
        }
    }

    func testPeriodTrackingMatchesTheReference() throws {
        for testCase in try loadAdvisorCases().periods {
            var periods: [String: PeriodTracker] = [:]
            for update in testCase.updates {
                engine.updatePeriods(&periods, provider: update.provider,
                                     window: update.window)
            }
            XCTAssertEqual(periods, testCase.expected, testCase.name)
        }
    }

    func testSubscriptionRowsMatchTheReference() throws {
        for testCase in try loadAdvisorCases().subscriptions {
            XCTAssertEqual(engine.rows(periods: testCase.periods, plans: testCase.plans),
                           testCase.expected, testCase.name)
        }
    }

    // MARK: - Verdict boundaries

    func testVerdictBoundaries() {
        XCTAssertEqual(engine.verdict(peaks: [9.99, 4]), .cancel)
        XCTAssertEqual(engine.verdict(peaks: [10, 4]), .downgrade)
        XCTAssertEqual(engine.verdict(peaks: [39.99, 5]), .downgrade)
        XCTAssertEqual(engine.verdict(peaks: [40, 5]), .keep)
        XCTAssertEqual(engine.verdict(peaks: [94.99, 5]), .keep)
        XCTAssertEqual(engine.verdict(peaks: [95, 5]), .upgrade)
    }

    func testOneCompletedPeriodIsNotEnoughToJudge() {
        XCTAssertEqual(engine.verdict(peaks: []), .unknown)
        XCTAssertEqual(engine.verdict(peaks: [3]), .unknown)
        XCTAssertEqual(engine.verdict(peaks: [3, 3]), .cancel)
    }

    // MARK: - Period roll-over

    private func window(_ pct: Double, resets: TimeInterval?) -> UsageWindow {
        UsageWindow(label: "week", usedPercent: pct,
                    resetsAt: resets.map { Date(timeIntervalSince1970: $0) },
                    approximate: false)
    }

    func testPeakRisesWithinAPeriod() {
        var periods: [String: PeriodTracker] = [:]
        for pct in [10.0, 44.0, 31.0] {
            engine.updatePeriods(&periods, provider: .claude,
                                 window: window(pct, resets: 100_000))
        }
        XCTAssertEqual(periods["Claude:week"]?.currentPeak, 44)
        XCTAssertEqual(periods["Claude:week"]?.done, [])
    }

    // resets_at drifts by seconds between fetches; only a real advance rolls over.
    func testJitterKeepsTheOriginalPeriodEnd() {
        var periods: [String: PeriodTracker] = [:]
        engine.updatePeriods(&periods, provider: .claude, window: window(10, resets: 100_000))
        engine.updatePeriods(&periods, provider: .claude, window: window(20, resets: 100_120))
        engine.updatePeriods(&periods, provider: .claude, window: window(30, resets: 99_910))
        XCTAssertEqual(periods["Claude:week"]?.currentEnd,
                       Date(timeIntervalSince1970: 100_000))
        XCTAssertEqual(periods["Claude:week"]?.done, [])
        XCTAssertEqual(periods["Claude:week"]?.currentPeak, 30)
    }

    func testARealAdvanceRollsThePeriodOver() {
        var periods: [String: PeriodTracker] = [:]
        engine.updatePeriods(&periods, provider: .claude, window: window(10, resets: 100_000))
        engine.updatePeriods(&periods, provider: .claude, window: window(62, resets: 100_000))
        engine.updatePeriods(&periods, provider: .claude, window: window(3, resets: 700_000))
        let entry = try? XCTUnwrap(periods["Claude:week"])
        XCTAssertEqual(entry?.done, [CompletedPeriod(end: Date(timeIntervalSince1970: 100_000),
                                                     peak: 62)])
        XCTAssertEqual(entry?.currentPeak, 3)
        XCTAssertEqual(entry?.currentEnd, Date(timeIntervalSince1970: 700_000))
    }

    func testCompletedPeriodsAreCappedAtSixty() {
        var periods: [String: PeriodTracker] = [:]
        for period in 0..<70 {
            let end = TimeInterval(100_000 + period * 604_800)
            engine.updatePeriods(&periods, provider: .claude,
                                 window: window(Double(period), resets: end))
        }
        XCTAssertEqual(periods["Claude:week"]?.done.count, SubscriptionEngine.periodCap)
        // The cap drops the oldest, not the newest.
        XCTAssertEqual(periods["Claude:week"]?.done.last?.peak, 68)
    }

    func testASnapshotUpdatesEveryWindow() {
        var periods: [String: PeriodTracker] = [:]
        let snapshot = UsageSnapshot(
            provider: .claude,
            windows: [UsageWindow(label: "5h", usedPercent: 20,
                                  resetsAt: Date(timeIntervalSince1970: 1_000),
                                  approximate: false),
                      UsageWindow(label: "week", usedPercent: 40,
                                  resetsAt: Date(timeIntervalSince1970: 100_000),
                                  approximate: false)],
            status: .ok, fetchedAt: Date(timeIntervalSince1970: 0))
        engine.updatePeriods(&periods, snapshot: snapshot)
        XCTAssertEqual(Set(periods.keys), ["Claude:5h", "Claude:week"])
    }

    func testANotConnectedSnapshotRecordsNothing() {
        var periods: [String: PeriodTracker] = [:]
        engine.updatePeriods(&periods, snapshot: UsageSnapshot(
            provider: .grok, windows: [], status: .notConnected,
            fetchedAt: Date(timeIntervalSince1970: 0)))
        XCTAssertTrue(periods.isEmpty)
    }

    // MARK: - Report rows

    func testTheReportPrefersTheBillingRelevantWindow() {
        let periods = [
            "Claude:5h": PeriodTracker(currentEnd: nil, currentPeak: 0,
                                       done: [CompletedPeriod(end: nil, peak: 20),
                                              CompletedPeriod(end: nil, peak: 30)]),
            "Claude:week": PeriodTracker(currentEnd: nil, currentPeak: 0,
                                         done: [CompletedPeriod(end: nil, peak: 96),
                                                CompletedPeriod(end: nil, peak: 91)]),
        ]
        let rows = engine.rows(periods: periods, plans: [:])
        XCTAssertEqual(rows.map(\.label), ["week"])
        XCTAssertEqual(rows.first?.verdict, .upgrade)
    }

    func testASavingIsStatedOnlyForACancellation() {
        let plans: [ProviderID: SubscriptionPlan] = [
            .codex: SubscriptionPlan(name: "Plus", monthlyCost: 20, currency: "USD"),
            .claude: SubscriptionPlan(name: "Max", monthlyCost: 200, currency: "USD"),
        ]
        let periods = [
            "Codex:week": PeriodTracker(done: [CompletedPeriod(end: nil, peak: 6),
                                               CompletedPeriod(end: nil, peak: 8)]),
            "Claude:week": PeriodTracker(done: [CompletedPeriod(end: nil, peak: 60),
                                                CompletedPeriod(end: nil, peak: 70)]),
        ]
        let rows = engine.rows(periods: periods, plans: plans)
        let codex = try? XCTUnwrap(rows.first { $0.provider == .codex })
        let claude = try? XCTUnwrap(rows.first { $0.provider == .claude })
        XCTAssertEqual(codex?.verdict, .cancel)
        XCTAssertEqual(codex?.saving, 20)
        XCTAssertEqual(claude?.verdict, .keep)
        XCTAssertNil(claude?.saving, "a keep verdict has no saving to state")
    }

    func testRowsWithoutAConfiguredPlanCarryUtilizationOnly() {
        let periods = ["Grok:week": PeriodTracker(done: [CompletedPeriod(end: nil, peak: 20),
                                                         CompletedPeriod(end: nil, peak: 30)])]
        let row = engine.rows(periods: periods, plans: [:]).first
        XCTAssertEqual(row?.peak, 30)
        XCTAssertEqual(row?.average, 25)
        XCTAssertNil(row?.monthlyCost)
        XCTAssertNil(row?.saving)
        XCTAssertNil(row?.plan)
    }

    func testRowsAreOrderedByProviderName() {
        let periods = ["Grok:week": PeriodTracker(), "Claude:week": PeriodTracker(),
                       "Gemini:~day": PeriodTracker(), "Codex:week": PeriodTracker()]
        XCTAssertEqual(engine.rows(periods: periods, plans: [:]).map(\.provider),
                       [.claude, .codex, .gemini, .grok])
    }
}
