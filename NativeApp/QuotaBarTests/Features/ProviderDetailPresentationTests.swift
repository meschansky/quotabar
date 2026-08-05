import XCTest
@testable import QuotaBar

/// The provider detail page's wording and the history chart's range handling.
/// Kept pure so a card can be checked for honesty without a running app.
final class ProviderDetailPresentationTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_715_200)

    private func window(label: String, used: Double, approximate: Bool = false,
                        forecast: UsageForecast? = nil,
                        threshold: Double = 85) -> MenuBarPresentation.Window {
        MenuBarPresentation.Window(
            label: label, usedPercent: used,
            resetsAt: now.addingTimeInterval(45 * 60.0),
            approximate: approximate, forecast: forecast, threshold: threshold)
    }

    private func forecast(label: String, used: Double, rate: Double?,
                          state: ForecastState, safeRate: Double? = nil,
                          spare: Double? = nil, emptyIn: TimeInterval? = nil,
                          leadTime: TimeInterval? = nil) -> UsageForecast {
        UsageForecast(label: label, usedPercent: used, rate: rate,
                      resetsAt: now.addingTimeInterval(45 * 60.0), state: state,
                      emptyIn: emptyIn, resetIn: 45 * 60.0, sparePercent: spare,
                      leadTime: leadTime, safeRate: safeRate)
    }

    private func row(_ provider: ProviderID,
                     windows: [MenuBarPresentation.Window],
                     status: ProviderStatus = .ok,
                     detail: String = "") -> MenuBarPresentation.Row {
        MenuBarPresentation.Row(provider: provider, status: status,
                                detail: detail, windows: windows)
    }

    // MARK: - Window card

    /// "5H WINDOW" was an abbreviation nobody says out loud.
    func testTheCardTitleSpellsTheWindowOut() {
        XCTAssertEqual(window(label: "5h", used: 95).cardTitle, "5-HOUR WINDOW")
        XCTAssertEqual(window(label: "week", used: 64).cardTitle, "WEEKLY WINDOW")
        XCTAssertEqual(window(label: "opus", used: 10).cardTitle, "OPUS WINDOW")
    }

    func testAMeasuredWindowShowsABarePercentage() {
        let measured = window(label: "5h", used: 95)
        XCTAssertEqual(measured.bigNumberText, "95")
        XCTAssertEqual(measured.unitText, "%")
    }

    /// An inferred number keeps its tilde and says so in the unit.
    func testAnInferredWindowIsMarkedInBothTheNumberAndTheUnit() {
        let inferred = window(label: "~day", used: 41, approximate: true)
        XCTAssertEqual(inferred.bigNumberText, "~41")
        XCTAssertEqual(inferred.unitText, "% est.")
        XCTAssertNil(inferred.projectedPercent, "no ghost on an inferred number")
    }

    func testThePaceRowStatesTheCurrentAndSafeBurnRates() {
        let paced = window(label: "5h", used: 95,
                           forecast: forecast(label: "5h", used: 95, rate: 6.5,
                                              state: .unsafe, safeRate: 4.1,
                                              emptyIn: 40 * 60.0,
                                              leadTime: 39 * 60.0))
        XCTAssertEqual(paced.burnText, "6.5%/h")
        XCTAssertEqual(paced.safeRateText, "≤4.1%/h")
        XCTAssertTrue(paced.hasPace)
    }

    /// Without a measured rate there is no pace to state, so the row is absent
    /// rather than showing a zero.
    func testThereIsNoPaceRowWithoutAMeasuredRate() {
        let gathering = window(label: "5h", used: 20,
                               forecast: forecast(label: "5h", used: 20,
                                                  rate: nil, state: .gathering))
        XCTAssertNil(gathering.burnText)
        XCTAssertNil(gathering.safeRateText)
        XCTAssertFalse(gathering.hasPace)
        XCTAssertFalse(window(label: "~day", used: 41, approximate: true).hasPace)
    }

    // MARK: - Header

    func testThePillNamesTheTightestWindowAndItsVerdict() {
        let claude = row(.claude, windows: [
            window(label: "5h", used: 95,
                   forecast: forecast(label: "5h", used: 95, rate: 6.5,
                                      state: .unsafe, emptyIn: 40 * 60.0)),
            window(label: "week", used: 64),
        ])
        XCTAssertEqual(claude.pillText, "5h at 95% — runs out early")
        XCTAssertEqual(claude.pillTint, Palette.over)
    }

    func testThePillFallsBackToTheReasonWhenThereIsNoUsage() {
        let codex = row(.codex, windows: [], status: .notConnected,
                        detail: "codex CLI not found")
        XCTAssertEqual(codex.pillText, "codex CLI not found")
        XCTAssertNotNil(codex.recoveryText)
    }

    func testProvenanceNamesHowTheNumberWasObtained() {
        // The age itself is localised, so only the provenance half is asserted.
        XCTAssertTrue(
            row(.claude, windows: [window(label: "5h", used: 20)])
                .provenanceText(isRefreshing: false,
                                lastRefresh: now.addingTimeInterval(-60),
                                now: now)
                .hasPrefix("Measured · updated "))
        XCTAssertTrue(
            row(.grok, windows: [window(label: "week", used: 20)])
                .provenanceText(isRefreshing: true, lastRefresh: now, now: now)
                .hasPrefix("From logs · "))
        XCTAssertTrue(
            row(.gemini, windows: [window(label: "~day", used: 41,
                                          approximate: true)])
                .provenanceText(isRefreshing: false, lastRefresh: nil, now: now)
                .hasPrefix("Estimated · "))
    }

    // MARK: - History range

    func testTheHistoryTabsAreLabelledForPeople() {
        XCTAssertEqual(HistoryRange.allCases.map(\.label),
                       ["24 hours", "Periods"])
        XCTAssertEqual(HistoryRange.day.label, "24 hours")
    }

    private func samples(_ offsets: [(TimeInterval, Double)]) -> [ActivitySample] {
        offsets.map {
            ActivitySample(timestamp: now.addingTimeInterval($0.0),
                           provider: .claude, label: "5h", usedPercent: $0.1,
                           resetsAt: nil)
        }
    }

    func testTheDayRangeKeepsOnlyTheLastTwentyFourHours() {
        let series = HistorySeries(samples: samples([
            (-72 * 3_600.0, 10), (-48 * 3_600.0, 20),
            (-6 * 3_600.0, 30), (-1 * 3_600.0, 40),
        ]))
        let lastDay = series.within(.day, now: now)
        XCTAssertEqual(lastDay.segments.flatMap(\.points).map(\.percent),
                       [30, 40])
    }

    func testTheDayRangeDropsSegmentsThatFallEntirelyOutsideIt() {
        let series = HistorySeries(samples: samples([
            (-72 * 3_600.0, 90), (-71 * 3_600.0, 5),
        ]))
        XCTAssertTrue(series.within(.day, now: now).isEmpty)
    }

    /// Periods compares the one that just ended with the one running now, so
    /// anything older is noise.
    func testThePeriodsRangeKeepsTheLastTwoPeriodsOnly() {
        let series = HistorySeries(samples: samples([
            (-72 * 3_600.0, 10), (-71 * 3_600.0, 80),
            (-48 * 3_600.0, 5), (-47 * 3_600.0, 60),
            (-6 * 3_600.0, 2), (-1 * 3_600.0, 40),
        ]))
        XCTAssertEqual(series.segments.count, 3)
        let lastTwo = series.within(.periods, now: now)
        XCTAssertEqual(lastTwo.segments.count, 2)
        XCTAssertEqual(lastTwo.segments.last?.points.map(\.percent), [2, 40])
    }

    // MARK: - One window per chart

    /// A provider with two quota windows records a sample per window at the
    /// same instant. Drawing them together interleaves two different series
    /// into one line — it renders as a comb of vertical strokes and makes the
    /// reset rule fire on every pair. The chart follows one window.
    func testAChartFollowsASingleWindowRatherThanInterleavingThem() {
        let mixed = (0..<6).flatMap { index -> [ActivitySample] in
            let at = now.addingTimeInterval(TimeInterval(-3_600 * (6 - index)))
            return [
                ActivitySample(timestamp: at, provider: .claude, label: "5h",
                               usedPercent: Double(20 + index), resetsAt: nil),
                ActivitySample(timestamp: at, provider: .claude, label: "week",
                               usedPercent: Double(60 + index), resetsAt: nil),
            ]
        }

        let interleaved = HistorySeries(samples: mixed)
        let single = HistorySeries(samples: mixed, label: "5h")

        XCTAssertGreaterThan(interleaved.segments.count, 1,
                             "sanity: mixing windows shatters the line")
        XCTAssertEqual(single.segments.count, 1)
        XCTAssertEqual(single.segments.first?.points.map(\.percent),
                       [20, 21, 22, 23, 24, 25])
        XCTAssertEqual(single.peakText, "peak 25%",
                       "the peak must belong to the plotted window")
    }

    /// The shortest window, which is the one the header pill and the Activity
    /// breakdown lead with. Providers report their windows shortest-first.
    func testThePlottedWindowIsTheProvidersFirstReportedOne() {
        let windows = [
            UsageWindow(label: "5h", usedPercent: 22, resetsAt: nil, approximate: false),
            UsageWindow(label: "week", usedPercent: 20, resetsAt: nil, approximate: false),
        ]

        XCTAssertEqual(HistorySeries.plottedLabel(windows: windows, samples: []), "5h")
        // With no live snapshot, fall back to the newest sample's own window
        // rather than plotting nothing.
        XCTAssertEqual(
            HistorySeries.plottedLabel(windows: [], samples: samples([(-3_600, 5)])),
            "5h")
        XCTAssertNil(HistorySeries.plottedLabel(windows: [], samples: []))
    }

    func testPeakTextIsAbsentWithoutHistoryRatherThanZero() {
        XCTAssertNil(HistorySeries(samples: []).peakText)
        XCTAssertEqual(HistorySeries(samples: samples([(-3_600, 95)])).peakText,
                       "peak 95%")
    }
}
