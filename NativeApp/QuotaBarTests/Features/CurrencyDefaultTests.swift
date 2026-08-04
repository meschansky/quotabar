import XCTest
@testable import QuotaBar

/// A price the user typed with no currency beside it is dollars.
///
/// It used to be inferred from `Locale.current`, which meant a Mac set to a
/// non-US region rendered USD subscriptions in its own currency — the same
/// number with the wrong symbol in front of it. These plans are billed in
/// dollars regardless of where the Mac is, and the Providers pane promises
/// nothing is guessed.
final class CurrencyDefaultTests: XCTestCase {

    func testTheDocumentedDefaultIsDollars() {
        XCTAssertEqual(SubscriptionPlan.defaultCurrency, "USD")
    }

    // MARK: - Stored on write

    func testEnteringAPriceRecordsTheDefaultCurrency() {
        let plan = PlanEditing.updating(nil, priceText: "100")
        XCTAssertEqual(plan?.monthlyCost, Decimal(100))
        XCTAssertEqual(plan?.currency, SubscriptionPlan.defaultCurrency)
    }

    /// A currency the user already has is theirs; the default only fills a gap.
    func testAnExistingCurrencySurvivesAPriceEdit() {
        let existing = SubscriptionPlan(name: "SuperGrok", monthlyCost: 30,
                                        currency: "EUR")
        let plan = PlanEditing.updating(existing, priceText: "35")
        XCTAssertEqual(plan?.currency, "EUR")
        XCTAssertEqual(plan?.monthlyCost, Decimal(35))
    }

    func testClearingAPriceDoesNotInventACurrency() {
        let plan = PlanEditing.updating(nil, priceText: "")
        XCTAssertNil(plan?.monthlyCost)
        XCTAssertNil(plan?.currency)
    }

    func testEditingOnlyThePlanNameDoesNotInventACurrency() {
        let plan = PlanEditing.updating(nil, planName: "Max 5×")
        XCTAssertEqual(plan?.name, "Max 5×")
        XCTAssertNil(plan?.currency)
    }

    // MARK: - Rendered without a locale guess

    func testMoneyWithoutACurrencyIsFormattedAsDollars() {
        XCTAssertEqual(
            SubscriptionReportPresentation.money(Decimal(100), currency: nil),
            "$100.00")
    }

    /// Built with the default parameter — the path the running app takes.
    func testTheReportDefaultsToDollarsRatherThanTheMacRegion() {
        let report = SubscriptionReportPresentation(rows: [
            SubscriptionRow(provider: .claude, label: "week", periods: 3,
                            peak: 92, average: 71, verdict: .keep,
                            plan: "Max 5×", monthlyCost: 100, currency: nil,
                            saving: nil),
        ])
        XCTAssertEqual(report.totalMonthlyText, "$100.00")
        XCTAssertEqual(report.rows.first?.priceText, "$100.00")
    }

    func testTheValueCoachDefaultsToDollarsRatherThanTheMacRegion() {
        let periods = [
            SubscriptionEngine.key(provider: .grok, label: "week"):
                PeriodTracker(currentEnd: nil, currentPeak: 0,
                              done: [4, 3, 2, 5].map {
                                  CompletedPeriod(end: nil, peak: $0)
                              }),
        ]
        let plans: [ProviderID: SubscriptionPlan] = [
            .grok: SubscriptionPlan(name: "SuperGrok", monthlyCost: 30,
                                    currency: nil),
        ]
        let rows = SubscriptionEngine().rows(periods: periods, plans: plans)
        let summary = SubscriptionValueEngine().assess(
            rows: rows, periods: periods, plans: plans,
            approximateProviders: [], now: Date())
        let presentation = SubscriptionValuePresentation(summary: summary)
        XCTAssertEqual(presentation.totalText, "$30.00")
        XCTAssertEqual(presentation.recoverableText, "$30.00")
        XCTAssertEqual(presentation.annualText, "$360.00")
    }
}
