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
