import XCTest
@testable import QuotaBar

final class DashboardPresentationTests: XCTestCase {

    private let engine = SubscriptionEngine()

    private func periods(_ label: String, peaks: [Double],
                         provider: String = "Claude") -> [String: PeriodTracker] {
        [
            "\(provider):\(label)": PeriodTracker(
                done: peaks.enumerated().map { index, peak in
                    CompletedPeriod(end: Date(timeIntervalSince1970:
                                                Double(index + 1) * 604_800),
                                    peak: peak)
                })
        ]
    }

    private func report(_ trackers: [String: PeriodTracker],
                        plans: [ProviderID: SubscriptionPlan] = [:])
        -> SubscriptionReportPresentation {
        SubscriptionReportPresentation(rows: engine.rows(periods: trackers, plans: plans))
    }

    // MARK: - Window selection

    func testTheReportPrefersTheLongestBillingRelevantWindow() {
        var trackers = periods("5h", peaks: [20, 30])
        trackers["Claude:week"] = periods("week", peaks: [90, 92])["Claude:week"]
        trackers["Claude:opus"] = periods("opus", peaks: [10, 12])["Claude:opus"]
        XCTAssertEqual(report(trackers).rows.map(\.label), ["week"])
    }

    func testOpusIsPreferredOverTheDayAndFiveHourWindows() {
        var trackers = periods("5h", peaks: [20, 30])
        trackers["Claude:opus"] = periods("opus", peaks: [10, 12])["Claude:opus"]
        XCTAssertEqual(report(trackers).rows.map(\.label), ["opus"])
    }

    func testAnApproximateDayWindowIsUsedWhenItIsAllThereIs() {
        let trackers = periods("~day", peaks: [50, 60], provider: "Gemini")
        XCTAssertEqual(report(trackers).rows.map(\.label), ["~day"])
    }

    // MARK: - Verdict boundaries

    func testVerdictBoundariesMatchTheReference() {
        XCTAssertEqual(report(periods("week", peaks: [9.99, 4])).rows.first?.verdict,
                       .cancel)
        XCTAssertEqual(report(periods("week", peaks: [10, 4])).rows.first?.verdict,
                       .downgrade)
        XCTAssertEqual(report(periods("week", peaks: [39.99, 5])).rows.first?.verdict,
                       .downgrade)
        XCTAssertEqual(report(periods("week", peaks: [40, 5])).rows.first?.verdict,
                       .keep)
        XCTAssertEqual(report(periods("week", peaks: [94.99, 5])).rows.first?.verdict,
                       .keep)
        XCTAssertEqual(report(periods("week", peaks: [95, 5])).rows.first?.verdict,
                       .upgrade)
    }

    func testFewerThanTwoPeriodsIsNotEnoughData() {
        let one = report(periods("week", peaks: [70])).rows.first
        XCTAssertEqual(one?.verdict, .unknown)
        XCTAssertTrue(one?.needsMoreData ?? false)
        XCTAssertEqual(one?.verdictText, "Not enough data — 1 completed period")

        let none = report(periods("week", peaks: [])).rows.first
        XCTAssertEqual(none?.verdictText, "Not enough data — 0 completed periods")
        XCTAssertEqual(none?.peakText, "—", "no periods means no peak, not zero")
        XCTAssertEqual(none?.averageText, "—")
    }

    // MARK: - Money

    func testWithoutAConfiguredPriceOnlyUtilizationIsShown() {
        let presentation = report(periods("week", peaks: [20, 30]))
        let row = try? XCTUnwrap(presentation.rows.first)
        XCTAssertNil(row?.planText)
        XCTAssertNil(row?.savingText)
        XCTAssertEqual(row?.peakText, "30%")
        XCTAssertEqual(row?.averageText, "25%")
        XCTAssertNotNil(presentation.priceHint, "the user should be told where to add prices")
    }

    func testAConfiguredPriceIsShownInItsOwnCurrency() {
        let plans: [ProviderID: SubscriptionPlan] = [
            .claude: SubscriptionPlan(name: "Max 20x", monthlyCost: 200, currency: "USD"),
        ]
        let presentation = report(periods("week", peaks: [60, 70]), plans: plans)
        let row = try? XCTUnwrap(presentation.rows.first)
        XCTAssertEqual(row?.planText, "Max 20x · $200.00/mo")
        XCTAssertNil(presentation.priceHint)
    }

    func testOnlyACancellationStatesASaving() {
        let plans: [ProviderID: SubscriptionPlan] = [
            .claude: SubscriptionPlan(name: "Max", monthlyCost: 200, currency: "USD"),
        ]
        let cancel = report(periods("week", peaks: [4, 6]), plans: plans).rows.first
        XCTAssertEqual(cancel?.verdict, .cancel)
        XCTAssertEqual(cancel?.savingText, "Cancelling saves $200.00/mo")

        let keep = report(periods("week", peaks: [60, 70]), plans: plans).rows.first
        XCTAssertEqual(keep?.verdict, .keep)
        XCTAssertNil(keep?.savingText, "a downgrade's saving would be a guess")

        let downgrade = report(periods("week", peaks: [20, 30]), plans: plans).rows.first
        XCTAssertEqual(downgrade?.verdict, .downgrade)
        XCTAssertNil(downgrade?.savingText)
    }

    func testANonDollarCurrencyIsRespected() {
        let plans: [ProviderID: SubscriptionPlan] = [
            .claude: SubscriptionPlan(name: "Pro", monthlyCost: 1_800, currency: "INR"),
        ]
        let row = report(periods("week", peaks: [60, 70]), plans: plans).rows.first
        XCTAssertEqual(row?.planText?.contains("1,800"), true, "got \(row?.planText ?? "nil")")
        XCTAssertNotEqual(row?.planText?.contains("$"), true)
    }

    // MARK: - History chart

    private func sample(_ ts: TimeInterval, _ percent: Double,
                        reset: TimeInterval? = 9_000) -> ActivitySample {
        ActivitySample(timestamp: Date(timeIntervalSince1970: ts), provider: .claude,
                       label: "5h", usedPercent: percent,
                       resetsAt: reset.map { Date(timeIntervalSince1970: $0) })
    }

    func testTheChartKeepsEverySampleItIsGiven() {
        let samples = (0..<10).map { sample(Double($0) * 600, Double($0) * 3) }
        let series = HistorySeries(samples: samples)
        XCTAssertEqual(series.pointCount, 10)
        XCTAssertEqual(series.segments.count, 1)
        XCTAssertEqual(series.peak, 27)
    }

    // A line plunging from 90% to 2% across a reset would read as a huge drop
    // in usage rather than the start of a new period.
    func testTheChartBreaksTheLineAtAReset() {
        let samples = [sample(0, 80), sample(600, 90), sample(1_200, 2),
                       sample(1_800, 9)]
        let series = HistorySeries(samples: samples)
        XCTAssertEqual(series.segments.count, 2)
        XCTAssertEqual(series.segments[0].points.map(\.percent), [80, 90])
        XCTAssertEqual(series.segments[1].points.map(\.percent), [2, 9])
        XCTAssertEqual(series.pointCount, 4, "no sample is dropped at the boundary")
    }

    func testTheChartBreaksOnAResetTimeRolloverWithoutADrop() {
        let samples = [sample(0, 30, reset: 5_000), sample(600, 31, reset: 5_000),
                       sample(1_200, 32, reset: 900_000)]
        XCTAssertEqual(HistorySeries(samples: samples).segments.count, 2)
    }

    func testSubMinuteResetJitterDoesNotBreakTheLine() {
        let samples = [sample(0, 30, reset: 5_000), sample(600, 31, reset: 5_000.4),
                       sample(1_200, 32, reset: 4_999.6)]
        XCTAssertEqual(HistorySeries(samples: samples).segments.count, 1)
    }

    func testTheChartOrdersUnsortedInput() {
        let samples = [sample(1_200, 30), sample(0, 10), sample(600, 20)]
        let series = HistorySeries(samples: samples)
        XCTAssertEqual(series.segments.first?.points.map(\.percent), [10, 20, 30])
    }

    func testAnEmptyHistoryIsEmptyRatherThanAZeroLine() {
        let series = HistorySeries(samples: [])
        XCTAssertTrue(series.isEmpty)
        XCTAssertNil(series.peak)
        XCTAssertEqual(series.pointCount, 0)
    }
}
