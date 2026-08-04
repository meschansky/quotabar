import XCTest
@testable import QuotaBar

final class OverviewPresentationTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_715_200)

    private func snapshot(_ provider: ProviderID,
                          windows: [(String, Double, TimeInterval, Bool)],
                          status: ProviderStatus = .ok,
                          detail: String = "") -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            windows: windows.map {
                UsageWindow(label: $0.0, usedPercent: $0.1,
                            resetsAt: now.addingTimeInterval($0.2),
                            approximate: $0.3)
            },
            status: status, detail: detail, fetchedAt: now)
    }

    private func forecast(label: String, used: Double, rate: Double,
                          resetIn: TimeInterval, state: ForecastState = .safe,
                          spare: Double? = 20) -> UsageForecast {
        UsageForecast(label: label, usedPercent: used, rate: rate,
                      resetsAt: now.addingTimeInterval(resetIn), state: state,
                      emptyIn: state == .unsafe ? 600 : nil, resetIn: resetIn,
                      sparePercent: spare,
                      leadTime: state == .unsafe ? resetIn - 600 : nil,
                      safeRate: nil)
    }

    func testDateTextUsesTheSuppliedUserLocaleAndTimeZone() {
        let presentation = OverviewPresentation(
            snapshots: [], now: Date(timeIntervalSince1970: 1_785_715_260),
            locale: Locale(identifier: "en_US_POSIX"),
            timeZone: TimeZone(secondsFromGMT: 0)!)
        XCTAssertEqual(presentation.dateText, "Monday 3 August · 0:01")
    }

    func testResetsIncludeEveryWindowAndSortByAscendingTime() {
        let presentation = OverviewPresentation(snapshots: [
            snapshot(.grok, windows: [("week", 34, 3 * 86_400.0, false)]),
            snapshot(.claude, windows: [("week", 64, 4 * 86_400.0, false),
                                        ("5h", 95, 45 * 60.0, false)]),
            snapshot(.codex, windows: [("5h", 12, 2 * 3_600.0, false)]),
        ], threshold: 85, now: now)
        XCTAssertEqual(presentation.resets.map(\.inText), ["45m", "2h", "3d", "4d"])
        XCTAssertEqual(presentation.resets.map(\.label), [
            "Claude · 5-hour window", "Codex · 5-hour window",
            "Grok · weekly window", "Claude · weekly window",
        ])
        XCTAssertEqual(presentation.resets.map(\.tint),
                       [Palette.over, Palette.ok, Palette.ok, Palette.watch])
    }

    func testLearningStateKeepsExactCopyWhenThereIsNoBanner() {
        let presentation = OverviewPresentation(
            snapshots: [snapshot(.claude, windows: [("5h", 20, 3_600, false)])],
            advisor: AdvisorSummary(), now: now)
        XCTAssertNil(presentation.banner)
        XCTAssertTrue(presentation.isLearning)
        XCTAssertEqual(presentation.learningText, "Learning your pace…")
    }

    func testCardsAlwaysFollowProviderOrderAndKeepUnavailableProvidersHonest() {
        let presentation = OverviewPresentation(snapshots: [
            snapshot(.grok, windows: [("week", 34, 3_600, false)]),
            snapshot(.claude, windows: [("5h", 95, 2_700, false)]),
        ], now: now)
        XCTAssertEqual(presentation.cards.map(\.provider),
                       ProviderCatalog.usageSupportedIDs)
        XCTAssertEqual(presentation.cards.map(\.percentText), ["95%", "—", "34%", "—"])
        XCTAssertNil(presentation.cards[1].usedPercent)
        XCTAssertNotNil(presentation.cards[1].recoveryText)
        XCTAssertNil(presentation.cards[3].usedPercent)
        XCTAssertNotNil(presentation.cards[3].recoveryText)
    }

    func testDisabledProvidersDoNotBecomeFakeUnavailableCards() {
        let presentation = OverviewPresentation(
            snapshots: [snapshot(.claude,
                                 windows: [("5h", 20, 3_600, false)])],
            providers: [.claude], now: now)

        XCTAssertEqual(presentation.cards.map(\.provider), [.claude])
    }

    func testNoConfiguredPriceKeepsTheHonestSpendFallback() {
        let row = SubscriptionRow(provider: .claude, label: "week", periods: 3,
                                  peak: 70, average: 60, verdict: .keep,
                                  plan: "Max", monthlyCost: nil,
                                  currency: "USD", saving: nil)
        let presentation = OverviewPresentation(
            snapshots: [], subscriptionRows: [row], now: now)
        XCTAssertNil(presentation.spend?.totalMonthlyText)
        XCTAssertEqual(presentation.spend?.fallbackText,
                       "Add your plan prices in Settings to see what each one costs you.")
    }

    func testApproximateCardSuppressesAProvidedForecastProjection() {
        let snapshot = snapshot(.gemini,
                                windows: [("~day", 41, 9 * 3_600.0, true)])
        let value = forecast(label: "~day", used: 41, rate: 5,
                             resetIn: 9 * 3_600.0)
        let presentation = OverviewPresentation(
            snapshots: [snapshot], forecasts: [.gemini: [value]], now: now)
        let card = presentation.cards[3]
        XCTAssertEqual(card.percentText, "~41%")
        XCTAssertNil(card.projectedPercent)
        XCTAssertEqual(card.noteText,
                       "Estimated — no forecast on inferred numbers")
    }
}
