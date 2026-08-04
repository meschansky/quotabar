import XCTest
@testable import QuotaBar

/// The coaching card above the subscriptions table.
final class SubscriptionValuePresentationTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_758_400)

    private func tracker(_ peaks: [Double]) -> PeriodTracker {
        PeriodTracker(currentEnd: now.addingTimeInterval(86_400),
                      currentPeak: 0,
                      done: peaks.map { CompletedPeriod(end: now, peak: $0) })
    }

    private func present(
        peaks: [ProviderID: [Double]],
        plans: [ProviderID: SubscriptionPlan],
        approximate: Set<ProviderID> = []
    ) -> SubscriptionValuePresentation {
        var periods: [String: PeriodTracker] = [:]
        for (provider, values) in peaks {
            periods[SubscriptionEngine.key(provider: provider, label: "week")] =
                tracker(values)
        }
        let rows = SubscriptionEngine().rows(periods: periods, plans: plans)
        let summary = SubscriptionValueEngine().assess(
            rows: rows, periods: periods, plans: plans,
            approximateProviders: approximate, now: now)
        return SubscriptionValuePresentation(summary: summary,
                                             localCurrency: "USD")
    }

    private func plan(_ name: String? = "Max 5×", cost: Decimal? = 100,
                      currency: String? = "USD",
                      renewal: Date? = nil) -> SubscriptionPlan {
        SubscriptionPlan(name: name, monthlyCost: cost, currency: currency,
                         renewalDate: renewal)
    }

    private func row(_ presentation: SubscriptionValuePresentation,
                     _ provider: ProviderID) -> SubscriptionValuePresentation.Row? {
        presentation.rows.first { $0.provider == provider }
    }

    // MARK: - Summary

    func testTheSummaryStatesTheTotalAndWhatIsRecoverable() {
        let presentation = present(
            peaks: [.claude: [70, 65, 80, 75], .grok: [4, 3, 2, 5]],
            plans: [.claude: plan(cost: 100), .grok: plan(cost: 30)])
        XCTAssertEqual(presentation.totalText, "$130.00")
        XCTAssertEqual(presentation.recoverableText, "$30.00")
        XCTAssertEqual(presentation.annualText, "$360.00")
    }

    /// No price entered means no money anywhere, never "$0.00".
    func testWithoutPricesTheSummaryShowsNoMoney() {
        let presentation = present(
            peaks: [.claude: [70, 65, 80, 75]],
            plans: [.claude: plan(nil, cost: nil, currency: nil)])
        XCTAssertNil(presentation.totalText)
        XCTAssertNil(presentation.recoverableText)
        XCTAssertNil(presentation.annualText)
        XCTAssertNotNil(presentation.priceHint)
    }

    func testUnlikeCurrenciesProduceNoTotalAndSayWhy() {
        let presentation = present(
            peaks: [.claude: [70, 65, 80, 75], .grok: [4, 3, 2, 5]],
            plans: [.claude: plan(cost: 100, currency: "USD"),
                    .grok: plan(cost: 30, currency: "EUR")])
        XCTAssertNil(presentation.totalText)
        XCTAssertEqual(presentation.mixedCurrencyNote,
                       "Plans are priced in more than one currency, so QuotaBar "
                           + "does not add them up.")
    }

    func testSubscriptionsStillLearningAreCounted() {
        let presentation = present(peaks: [.claude: [50]],
                                   plans: [.claude: plan()])
        XCTAssertEqual(presentation.learningText, "1 still learning")
    }

    // MARK: - Rows

    func testACancellationRowCarriesItsChipConfidenceAndSaving() {
        let presentation = present(peaks: [.grok: [4, 3, 2, 5]],
                                   plans: [.grok: plan("SuperGrok", cost: 30)])
        let grok = row(presentation, .grok)
        XCTAssertEqual(grok?.actionChip, "CONSIDER CANCELLING")
        XCTAssertEqual(grok?.actionTint, Palette.over)
        XCTAssertEqual(grok?.actionSentence, "Consider cancelling")
        XCTAssertEqual(grok?.confidenceChip, "Medium confidence")
        XCTAssertEqual(grok?.savingText, "Saves $30.00/mo · $360.00/yr potential")
    }

    func testADowngradeRowShowsNoFigure() {
        let presentation = present(peaks: [.codex: [22, 30, 25, 18]],
                                   plans: [.codex: plan("Plus", cost: 20)])
        let codex = row(presentation, .codex)
        XCTAssertEqual(codex?.actionChip, "REVIEW")
        XCTAssertNil(codex?.savingText)
    }

    func testTheWhyDisclosureShowsTheNumbersBehindTheVerdict() {
        let presentation = present(peaks: [.grok: [4, 3, 2, 5]],
                                   plans: [.grok: plan(cost: 30)])
        let why = row(presentation, .grok)?.whyLines ?? []
        XCTAssertTrue(why.contains { $0.contains("4 completed periods") })
        XCTAssertTrue(why.contains { $0.contains("below 10%") })
    }

    func testARenewalCountdownAppearsOnlyWhenConfiguredAndAhead() {
        let ahead = present(
            peaks: [.claude: [70, 65, 80, 75]],
            plans: [.claude: plan(renewal: now.addingTimeInterval(12 * 86_400.0))])
        XCTAssertEqual(row(ahead, .claude)?.renewalText, "renews in 12d")

        let none = present(peaks: [.claude: [70, 65, 80, 75]],
                           plans: [.claude: plan()])
        XCTAssertNil(row(none, .claude)?.renewalText)
    }

    // MARK: - Accessibility

    func testARowReadsAsOneSentence() {
        let presentation = present(peaks: [.grok: [4, 3, 2, 5]],
                                   plans: [.grok: plan("SuperGrok", cost: 30)])
        XCTAssertEqual(
            row(presentation, .grok)?.accessibilityLabel,
            "Grok, consider cancelling, medium confidence, 4 completed periods, "
                + "saves $30.00 per month.")
    }

    func testTheCoachNeverDemands() {
        let presentation = present(
            peaks: [.claude: [70, 65, 80, 75], .grok: [4, 3, 2, 5]],
            plans: [.claude: plan(), .grok: plan(cost: 30)])
        let text = presentation.rows.flatMap {
            [$0.actionSentence, $0.accessibilityLabel] + $0.evidence + $0.whyLines
        } + [presentation.footnote]
        for banned in ["you must", "guaranteed", "waste", "definitely"] {
            for sentence in text {
                XCTAssertFalse(sentence.lowercased().contains(banned),
                               "\"\(sentence)\" contains \"\(banned)\"")
            }
        }
    }
}
