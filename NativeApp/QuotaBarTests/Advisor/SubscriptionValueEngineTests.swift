import XCTest
@testable import QuotaBar

/// Coaching built on `SubscriptionEngine`'s evidence, never replacing its
/// verdict. Almost every rule here is about refusing to state a figure the
/// app cannot support.
final class SubscriptionValueEngineTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_758_400)
    private let engine = SubscriptionValueEngine()

    private func tracker(_ peaks: [Double]) -> PeriodTracker {
        PeriodTracker(currentEnd: now.addingTimeInterval(86_400),
                      currentPeak: 0,
                      done: peaks.enumerated().map { index, peak in
                          CompletedPeriod(
                              end: now.addingTimeInterval(
                                  TimeInterval(index - peaks.count) * 604_800.0),
                              peak: peak)
                      })
    }

    private func plan(_ name: String? = "Max 5×",
                      cost: Decimal? = 100,
                      currency: String? = "USD",
                      renewal: Date? = nil) -> SubscriptionPlan {
        SubscriptionPlan(name: name, monthlyCost: cost, currency: currency,
                         renewalDate: renewal)
    }

    private func assess(
        peaks: [ProviderID: [Double]],
        plans: [ProviderID: SubscriptionPlan],
        approximate: Set<ProviderID> = []
    ) -> SubscriptionValueSummary {
        var periods: [String: PeriodTracker] = [:]
        for (provider, values) in peaks {
            let label = provider == .gemini ? "~day" : "week"
            periods[SubscriptionEngine.key(provider: provider, label: label)] =
                tracker(values)
        }
        let rows = SubscriptionEngine().rows(periods: periods, plans: plans)
        return engine.assess(rows: rows, periods: periods, plans: plans,
                             approximateProviders: approximate, now: now)
    }

    private func only(_ summary: SubscriptionValueSummary,
                      _ provider: ProviderID) -> SubscriptionValueAssessment? {
        summary.assessments.first { $0.provider == provider }
    }

    // MARK: - Confidence

    /// Aligned to `SubscriptionEngine.minimumPeriods`: "learning" covers
    /// exactly the range in which no verdict exists.
    func testConfidenceRisesAtTheDocumentedBoundaries() {
        let cases: [(Int, EvidenceConfidence)] = [
            (0, .learning), (1, .learning), (2, .low), (3, .low),
            (4, .medium), (7, .medium), (8, .high), (20, .high),
        ]
        for (count, expected) in cases {
            let summary = assess(peaks: [.claude: Array(repeating: 50, count: count)],
                                 plans: [.claude: plan()])
            XCTAssertEqual(only(summary, .claude)?.confidence, expected,
                           "\(count) periods")
        }
    }

    func testLearningConfidenceMatchesTheVerdictEngineThreshold() {
        let below = assess(peaks: [.claude: [50]], plans: [.claude: plan()])
        XCTAssertEqual(only(below, .claude)?.confidence, .learning)
        XCTAssertEqual(only(below, .claude)?.verdict, .unknown)
        XCTAssertEqual(SubscriptionEngine.minimumPeriods, 2)
    }

    /// Inferred usage cannot become strong evidence however long it runs.
    func testApproximateEvidenceIsCappedAtLowConfidence() {
        let summary = assess(peaks: [.gemini: Array(repeating: 5, count: 20)],
                             plans: [.gemini: plan(cost: 20)],
                             approximate: [.gemini])
        XCTAssertEqual(only(summary, .gemini)?.confidence, .low)
        XCTAssertNotNil(only(summary, .gemini)?.limitation)
    }

    // MARK: - Low-usage streak

    func testTheStreakCountsConsecutiveQuietPeriodsFromTheNewestBack() {
        let summary = assess(peaks: [.grok: [50, 4, 3, 2]],
                             plans: [.grok: plan(cost: 30)])
        XCTAssertEqual(only(summary, .grok)?.lowUsageStreak, 3)
    }

    func testTheStreakStopsAtTheFirstBusyPeriod() {
        let summary = assess(peaks: [.grok: [2, 2, 60, 3]],
                             plans: [.grok: plan(cost: 30)])
        XCTAssertEqual(only(summary, .grok)?.lowUsageStreak, 1)
    }

    func testAProviderThatIsNeverQuietHasNoStreak() {
        let summary = assess(peaks: [.claude: [70, 80, 75, 90]],
                             plans: [.claude: plan()])
        XCTAssertEqual(only(summary, .claude)?.lowUsageStreak, 0)
    }

    // MARK: - Actions and money

    func testABarelyUsedPlanIsOfferedForCancellationWithItsOwnPrice() {
        let summary = assess(peaks: [.grok: [4, 3, 2, 5]],
                             plans: [.grok: plan("SuperGrok", cost: 30)])
        let grok = only(summary, .grok)
        XCTAssertEqual(grok?.verdict, .cancel)
        XCTAssertEqual(grok?.action, .considerCancelling)
        XCTAssertEqual(grok?.monthlyRecoverable, Decimal(30))
        XCTAssertEqual(grok?.potentialAnnualSaving, Decimal(360))
    }

    /// What a smaller plan costs is not something QuotaBar knows.
    func testADowngradeNeverInventsASaving() {
        let summary = assess(peaks: [.codex: [22, 30, 25, 18]],
                             plans: [.codex: plan("Plus", cost: 20)])
        let codex = only(summary, .codex)
        XCTAssertEqual(codex?.verdict, .downgrade)
        XCTAssertEqual(codex?.action, .review)
        XCTAssertNil(codex?.monthlyRecoverable)
        XCTAssertNil(codex?.potentialAnnualSaving)
    }

    func testWithNoPriceEnteredNoRowStatesMoney() {
        let summary = assess(peaks: [.grok: [4, 3, 2, 5]],
                             plans: [.grok: plan(nil, cost: nil, currency: nil)])
        let grok = only(summary, .grok)
        XCTAssertEqual(grok?.action, .considerCancelling)
        XCTAssertNil(grok?.monthlyRecoverable)
        XCTAssertNil(grok?.potentialAnnualSaving)
        XCTAssertNil(summary.recoverableMonthly)
    }

    func testNotEnoughEvidenceNeverProducesACancellation() {
        let summary = assess(peaks: [.grok: [2]], plans: [.grok: plan(cost: 30)])
        let grok = only(summary, .grok)
        XCTAssertEqual(grok?.action, .needsData)
        XCTAssertNil(grok?.monthlyRecoverable)
    }

    /// Hitting the ceiling is evidence for keeping, not for an upgrade whose
    /// price QuotaBar does not have.
    func testHittingTheCeilingKeepsThePlanAndSaysWhy() {
        let summary = assess(peaks: [.claude: [96, 98, 97, 99]],
                             plans: [.claude: plan()])
        let claude = only(summary, .claude)
        XCTAssertEqual(claude?.verdict, .upgrade)
        XCTAssertEqual(claude?.action, .keep)
        XCTAssertTrue(claude?.evidence.contains { $0.contains("99%") } == true)
    }

    func testAWellMatchedPlanIsKept() {
        let summary = assess(peaks: [.claude: [70, 65, 80, 75]],
                             plans: [.claude: plan()])
        XCTAssertEqual(only(summary, .claude)?.action, .keep)
    }

    // MARK: - Summary totals

    func testTheSummaryAddsUpOnlyWhatShareOneCurrency() {
        let summary = assess(
            peaks: [.claude: [70, 65, 80, 75], .grok: [4, 3, 2, 5]],
            plans: [.claude: plan(cost: 100), .grok: plan(cost: 30)])
        XCTAssertEqual(summary.totalMonthly, Decimal(130))
        XCTAssertEqual(summary.recoverableMonthly, Decimal(30))
        XCTAssertEqual(summary.potentialAnnual, Decimal(360))
    }

    func testUnlikeCurrenciesAreNeverAdded() {
        let summary = assess(
            peaks: [.claude: [70, 65, 80, 75], .grok: [4, 3, 2, 5]],
            plans: [.claude: plan(cost: 100, currency: "USD"),
                    .grok: plan(cost: 30, currency: "EUR")])
        XCTAssertNil(summary.totalMonthly)
        XCTAssertNil(summary.currency)
    }

    /// A cancellation on two periods of evidence is not yet worth banking.
    func testOnlyConfidentCancellationsCountTowardsRecoverable() {
        let summary = assess(peaks: [.grok: [4, 3]],
                             plans: [.grok: plan(cost: 30)])
        XCTAssertEqual(only(summary, .grok)?.action, .considerCancelling)
        XCTAssertEqual(only(summary, .grok)?.confidence, .low)
        XCTAssertNil(summary.recoverableMonthly)
    }

    func testSubscriptionsStillLearningAreCounted() {
        let summary = assess(peaks: [.claude: [50], .codex: [22, 30, 25, 18]],
                             plans: [.claude: plan(), .codex: plan(cost: 20)])
        XCTAssertEqual(summary.learningCount, 1)
    }

    // MARK: - Renewal

    func testAFutureRenewalIsCountedDown() {
        let summary = assess(
            peaks: [.claude: [70, 65, 80, 75]],
            plans: [.claude: plan(renewal: now.addingTimeInterval(12 * 86_400.0))])
        XCTAssertEqual(only(summary, .claude)?.renewalText, "renews in 12d")
    }

    /// A date that has passed shows nothing, never a negative countdown.
    func testAPastRenewalIsSilent() {
        let summary = assess(
            peaks: [.claude: [70, 65, 80, 75]],
            plans: [.claude: plan(renewal: now.addingTimeInterval(-86_400))])
        XCTAssertNil(only(summary, .claude)?.renewalText)
    }

    func testNoRenewalDateIsNeverInferred() {
        let summary = assess(peaks: [.claude: [70, 65, 80, 75]],
                             plans: [.claude: plan()])
        XCTAssertNil(only(summary, .claude)?.renewalDate)
        XCTAssertNil(only(summary, .claude)?.renewalText)
    }

    // MARK: - Language

    func testTheCoachNeverDemandsOrGuarantees() {
        let summary = assess(
            peaks: [.claude: [70, 65, 80, 75], .grok: [4, 3, 2, 5],
                    .codex: [22, 30, 25, 18]],
            plans: [.claude: plan(), .grok: plan(cost: 30),
                    .codex: plan("Plus", cost: 20)])
        let text = summary.assessments.flatMap { $0.evidence }
            + summary.assessments.compactMap(\.limitation)
        for banned in ["you must", "guaranteed", "waste", "definitely"] {
            for sentence in text {
                XCTAssertFalse(sentence.lowercased().contains(banned),
                               "\"\(sentence)\" contains \"\(banned)\"")
            }
        }
    }
}

/// The renewal field must not break records written before it existed.
final class SubscriptionPlanCodingTests: XCTestCase {

    func testAPlanWrittenBeforeRenewalDatesStillDecodes() throws {
        let legacy = Data("""
        {"plan":"Max 5×","monthly_cost":100,"currency":"USD"}
        """.utf8)
        let decoded = try JSONDecoder.llmUsage.decode(SubscriptionPlan.self,
                                                      from: legacy)
        XCTAssertEqual(decoded.name, "Max 5×")
        XCTAssertEqual(decoded.monthlyCost, Decimal(100))
        XCTAssertNil(decoded.renewalDate)
    }

    func testAPlanWithARenewalDateRoundTrips() throws {
        let plan = SubscriptionPlan(name: "Plus", monthlyCost: 20,
                                    currency: "USD",
                                    renewalDate: Date(timeIntervalSince1970: 1_785_758_400))
        let data = try JSONEncoder.llmUsage.encode(plan)
        XCTAssertEqual(try JSONDecoder.llmUsage.decode(SubscriptionPlan.self,
                                                       from: data), plan)
    }
}
