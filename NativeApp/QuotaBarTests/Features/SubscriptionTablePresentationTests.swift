import XCTest
@testable import QuotaBar

/// The subscription table's columns and verdict chips. Prices are only ever
/// what the user typed, so most of what is asserted here is what the table
/// refuses to say.
final class SubscriptionTablePresentationTests: XCTestCase {

    private func source(_ provider: ProviderID,
                        verdict: SubscriptionVerdict,
                        periods: Int = 3,
                        peak: Double? = 92,
                        average: Double? = 71,
                        plan: String? = "Max 5×",
                        cost: Decimal? = 100,
                        saving: Decimal? = nil) -> SubscriptionRow {
        SubscriptionRow(provider: provider, label: "week", periods: periods,
                        peak: peak, average: average, verdict: verdict,
                        plan: plan, monthlyCost: cost, currency: "USD",
                        saving: saving)
    }

    private func row(_ source: SubscriptionRow)
        -> SubscriptionReportPresentation.Row {
        SubscriptionReportPresentation(rows: [source], localCurrency: "USD")
            .rows[0]
    }

    // MARK: - Totals

    /// The average is taken over the same plans the total is, so the effective
    /// figure is one the user can reproduce by dividing what is on screen.
    func testEffectiveCostDividesTheTotalByThePricedAverage() {
        let presentation = SubscriptionReportPresentation(rows: [
            source(.claude, verdict: .keep, average: 73, cost: 100),
            source(.codex, verdict: .keep, average: 41, cost: 20),
            source(.grok, verdict: .cancel, average: 3, cost: 30, saving: 30),
        ], localCurrency: "USD")
        XCTAssertEqual(presentation.totalMonthlyText, "$150.00")
        XCTAssertEqual(presentation.averageUtilisationText, "39%")
        XCTAssertEqual(presentation.averageUtilisationBasis, "across priced plans")
        XCTAssertEqual(presentation.effectiveCostText, "$3.85")
        XCTAssertEqual(presentation.annualText, "$1,800.00/yr · 3 plans")
    }

    /// No price, no derived figure — never a "$0.00" that would read as free.
    func testUnpricedPlansProduceNoTotalAndNoEffectiveCost() {
        let presentation = SubscriptionReportPresentation(
            rows: [source(.claude, verdict: .keep, cost: nil)],
            localCurrency: "USD")
        XCTAssertNil(presentation.totalMonthlyText)
        XCTAssertNil(presentation.annualText)
        XCTAssertNil(presentation.effectiveCostText)
        XCTAssertEqual(presentation.averageUtilisationBasis,
                       "across measured plans")
    }

    func testRecoverableStatesTheAnnualFigureOnlyForCancellations() {
        let presentation = SubscriptionReportPresentation(rows: [
            source(.claude, verdict: .keep, cost: 100),
            source(.grok, verdict: .cancel, peak: 5, average: 3, cost: 30,
                   saving: 30),
            // A downgrade names no saving: what a smaller plan costs is not
            // something this app knows.
            source(.codex, verdict: .downgrade, peak: 30, average: 20,
                   cost: 20),
        ], localCurrency: "USD")
        XCTAssertEqual(presentation.recoverableText, "≈$30.00")
        XCTAssertEqual(presentation.recoverableAnnualText, "$360.00/yr")
        XCTAssertEqual(presentation.recoverableNote, "Grok is barely used")
    }

    /// The history column draws measured periods only — an unmeasured provider
    /// gets no bars rather than a row of flat ones implying quiet periods.
    func testPeriodPeaksReachTheRowAndDefaultToEmpty() {
        let presentation = SubscriptionReportPresentation(
            rows: [source(.claude, verdict: .keep),
                   source(.gemini, verdict: .unknown, periods: 1, peak: nil,
                          average: nil, plan: nil, cost: nil)],
            periodPeaks: [.claude: [72, 68, 75, 80]],
            localCurrency: "USD")
        XCTAssertEqual(presentation.rows[0].periodPeaks, [72, 68, 75, 80])
        XCTAssertEqual(presentation.rows[1].periodPeaks, [])
    }

    // MARK: - Columns

    /// The table gives plan and price their own columns, so neither can be
    /// mistaken for part of the other.
    func testPlanAndPriceAreSeparateColumns() {
        let claude = row(source(.claude, verdict: .keep))
        XCTAssertEqual(claude.planName, "Max 5×")
        XCTAssertEqual(claude.priceText, "$100.00")
    }

    func testAnUnpricedPlanShowsAnEmDashRatherThanZero() {
        let gemini = row(source(.gemini, verdict: .unknown, periods: 1,
                                peak: nil, average: nil, plan: nil, cost: nil))
        XCTAssertNil(gemini.planName)
        XCTAssertNil(gemini.priceText)
        XCTAssertEqual(gemini.utilisationText, "—")
        XCTAssertNil(gemini.averagePercent)
        XCTAssertNil(gemini.peakPercent)
    }

    func testUtilisationReadsAverageThenPeak() {
        let claude = row(source(.claude, verdict: .keep))
        XCTAssertEqual(claude.utilisationText, "71 / 92%")
        XCTAssertEqual(claude.averagePercent, 71)
        XCTAssertEqual(claude.peakPercent, 92)
    }

    // MARK: - Verdict chips

    func testEachVerdictHasItsOwnChipAndTint() {
        XCTAssertEqual(row(source(.claude, verdict: .keep)).verdictChip, "KEEP")
        XCTAssertEqual(row(source(.claude, verdict: .keep)).verdictTint,
                       Palette.ok)
        XCTAssertEqual(row(source(.codex, verdict: .downgrade)).verdictChip,
                       "DOWNGRADE")
        XCTAssertEqual(row(source(.codex, verdict: .downgrade)).verdictTint,
                       Palette.watch)
        XCTAssertEqual(row(source(.grok, verdict: .cancel)).verdictChip, "CANCEL")
        XCTAssertEqual(row(source(.grok, verdict: .cancel)).verdictTint,
                       Palette.over)
        XCTAssertEqual(row(source(.claude, verdict: .upgrade)).verdictChip,
                       "UPGRADE")
        XCTAssertEqual(row(source(.gemini, verdict: .unknown)).verdictChip,
                       "NEEDS DATA")
        XCTAssertEqual(row(source(.gemini, verdict: .unknown)).verdictTint,
                       Palette.tertiary)
    }

    /// Only a cancellation names a figure: what a smaller plan would cost is
    /// not something this app knows.
    func testOnlyACancellationNamesASaving() {
        XCTAssertEqual(
            row(source(.grok, verdict: .cancel, cost: 30, saving: 30))
                .verdictNote, "Saves $30.00/mo")
        XCTAssertEqual(row(source(.codex, verdict: .downgrade)).verdictNote,
                       "A smaller plan would do")
        XCTAssertEqual(row(source(.claude, verdict: .keep)).verdictNote,
                       "Well matched")
        XCTAssertEqual(row(source(.claude, verdict: .upgrade)).verdictNote,
                       "Hitting the ceiling")
    }

    func testNeedsDataCountsTheCompletedPeriods() {
        XCTAssertEqual(
            row(source(.gemini, verdict: .unknown, periods: 1)).verdictNote,
            "1 completed period")
        XCTAssertEqual(
            row(source(.gemini, verdict: .unknown, periods: 4)).verdictNote,
            "4 completed periods")
    }

    /// A cancellation with no price entered still gets its chip, but must not
    /// invent a figure to go with it.
    func testACancellationWithoutAPriceNamesNoFigure() {
        let row = row(source(.grok, verdict: .cancel, plan: nil, cost: nil,
                             saving: nil))
        XCTAssertEqual(row.verdictChip, "CANCEL")
        XCTAssertEqual(row.verdictNote, "Barely used")
    }
}
