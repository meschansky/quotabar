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

    /// A window is "at risk" when the forecast says it ends the period past
    /// the user's own alert threshold — the same line the app promised to warn
    /// on, so moving the threshold moves the count.
    func testWindowsAtRiskCountsForecastsPastTheUsersThreshold() {
        let snapshots = [
            snapshot(.claude, windows: [("5h", 78, 2_700, false),
                                        ("week", 55, 3 * 86_400.0, false)]),
            snapshot(.codex, windows: [("5h", 14, 3 * 3_600.0, false)]),
        ]
        let forecasts: [ProviderID: [UsageForecast]] = [
            .claude: [forecast(label: "5h", used: 78, rate: 18.7,
                               resetIn: 2_700, state: .unsafe, spare: nil),
                      forecast(label: "week", used: 55, rate: 0.1,
                               resetIn: 3 * 86_400.0)],
            .codex: [forecast(label: "5h", used: 14, rate: 2,
                              resetIn: 3 * 3_600.0)],
        ]
        let presentation = OverviewPresentation(
            snapshots: snapshots, forecasts: forecasts, threshold: 85, now: now)
        let risk = presentation.kpis.first { $0.id == "risk" }
        XCTAssertEqual(risk?.value, "1")
        XCTAssertEqual(risk?.unit, "of 3")
        XCTAssertEqual(risk?.tint, Palette.watch)
        XCTAssertEqual(risk?.sub, "Claude 5h — dry 35m before reset")
    }

    func testWindowsAtRiskStaysSilentAndGreenWhenNothingIsForecastToRunDry() {
        let presentation = OverviewPresentation(
            snapshots: [snapshot(.claude, windows: [("5h", 20, 3_600, false)])],
            forecasts: [.claude: [forecast(label: "5h", used: 20, rate: 2,
                                           resetIn: 3_600)]],
            threshold: 85, now: now)
        let risk = presentation.kpis.first { $0.id == "risk" }
        XCTAssertEqual(risk?.value, "0")
        XCTAssertEqual(risk?.tint, Palette.ok)
        XCTAssertEqual(risk?.sub, "nothing forecast to run dry")
    }

    /// An inferred number is not evidence of risk, so Gemini can never push
    /// the count up — but it is still counted in the denominator.
    func testAnApproximateWindowIsCountedButNeverCalledAtRisk() {
        let presentation = OverviewPresentation(
            snapshots: [snapshot(.gemini,
                                 windows: [("~day", 97, 9 * 3_600.0, true)])],
            forecasts: [.gemini: [forecast(label: "~day", used: 97, rate: 9,
                                           resetIn: 9 * 3_600.0,
                                           state: .unsafe, spare: nil)]],
            threshold: 85, now: now)
        let risk = presentation.kpis.first { $0.id == "risk" }
        XCTAssertEqual(risk?.value, "0")
        XCTAssertEqual(risk?.unit, "of 1")
    }

    func testCapacityKPISumsRankedProvidersAndNamesTheRoomiest() {
        var advisor = AdvisorSummary()
        advisor.taskSizes = [.feature: 2]
        advisor.ranked = [
            RankedProvider(provider: .codex, capacityHours: 9,
                           approximate: false, estimated: false),
            RankedProvider(provider: .grok, capacityHours: 6,
                           approximate: false, estimated: false),
        ]
        let presentation = OverviewPresentation(
            snapshots: [snapshot(.codex, windows: [("5h", 14, 3_600, false)])],
            advisor: advisor, threshold: 85, now: now)
        let capacity = presentation.kpis.first { $0.id == "capacity" }
        XCTAssertEqual(capacity?.value, "≈15h")
        XCTAssertEqual(capacity?.sub, "Codex holds the most headroom")
        XCTAssertEqual(capacity?.tint, Palette.ok)
    }

    func testCapacityKPISaysNothingRatherThanZeroWhileStillLearning() {
        let presentation = OverviewPresentation(
            snapshots: [snapshot(.claude, windows: [("5h", 20, 3_600, false)])],
            threshold: 85, now: now)
        let capacity = presentation.kpis.first { $0.id == "capacity" }
        XCTAssertEqual(capacity?.value, "—")
        XCTAssertEqual(capacity?.sub, "Learning your pace…")
    }

    func testSpendKPIAndSegmentsStaySilentWithoutAConfiguredPrice() {
        let row = SubscriptionRow(provider: .claude, label: "week", periods: 3,
                                  peak: 70, average: 60, verdict: .keep,
                                  plan: "Max", monthlyCost: nil,
                                  currency: "USD", saving: nil)
        let presentation = OverviewPresentation(
            snapshots: [], subscriptionRows: [row], now: now)
        let spend = presentation.kpis.first { $0.id == "spend" }
        XCTAssertEqual(spend?.value, "—")
        XCTAssertEqual(presentation.spend?.segments, [])
    }

    func testSpendSegmentsRankByCostAndSumToTheWholeBar() {
        let rows = [
            SubscriptionRow(provider: .codex, label: "week", periods: 3,
                            peak: 40, average: 30, verdict: .keep, plan: "Plus",
                            monthlyCost: 20, currency: "USD", saving: nil),
            SubscriptionRow(provider: .claude, label: "week", periods: 3,
                            peak: 80, average: 70, verdict: .keep, plan: "Max",
                            monthlyCost: 60, currency: "USD", saving: nil),
        ]
        let presentation = OverviewPresentation(
            snapshots: [], subscriptionRows: rows, now: now)
        let segments = presentation.spend?.segments ?? []
        XCTAssertEqual(segments.map(\.provider), [.claude, .codex])
        XCTAssertEqual(segments.map(\.fraction).reduce(0, +), 1, accuracy: 0.0001)
        XCTAssertEqual(segments.first?.label, "Claude $60.00")
    }

    func testThresholdTextRestatesTheSettingThatColoursTheScreen() {
        XCTAssertEqual(
            OverviewPresentation(snapshots: [], threshold: 60, now: now)
                .thresholdText,
            "Alert threshold 60%")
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

    func testRowsAlwaysFollowProviderOrderAndKeepUnavailableProvidersHonest() {
        let presentation = OverviewPresentation(snapshots: [
            snapshot(.grok, windows: [("week", 34, 3_600, false)]),
            snapshot(.claude, windows: [("5h", 95, 2_700, false)]),
        ], now: now)
        XCTAssertEqual(presentation.providerRows.map(\.provider),
                       ProviderCatalog.usageSupportedIDs)
        let unavailable = "\u{2014}"
        XCTAssertEqual(presentation.providerRows.map(\.percentText),
                       ["95%", unavailable, "34%", unavailable, unavailable])
        XCTAssertTrue(presentation.providerRows[1].isUnavailable)
        XCTAssertEqual(presentation.providerRows[1].burnText, "—")
        XCTAssertFalse(presentation.providerRows[1].shortNote.isEmpty)
        XCTAssertTrue(presentation.providerRows[3].isUnavailable)
    }

    func testDisabledProvidersDoNotBecomeFakeUnavailableRows() {
        let presentation = OverviewPresentation(
            snapshots: [snapshot(.claude,
                                 windows: [("5h", 20, 3_600, false)])],
            providers: [.claude], now: now)

        XCTAssertEqual(presentation.providerRows.map(\.provider), [.claude])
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
        let row = presentation.providerRows[3]
        XCTAssertEqual(row.percentText, "~41%")
        XCTAssertNil(row.windows[0].projectedPercent)
        XCTAssertEqual(row.shortNote, "estimated")
    }

    // MARK: - Setup guidance

    func testSetupRowsNameTheProvidersThatCannotReportAndHowToFixThem() {
        let presentation = OverviewPresentation(
            snapshots: [
                snapshot(.claude, windows: [], status: .error,
                         detail: "not signed in to Claude Code"),
                snapshot(.codex, windows: [("5h", 22, 3_600, false)]),
            ],
            providers: [.claude, .codex],
            now: now)

        XCTAssertEqual(presentation.setupRows.map(\.provider), [.claude])
        XCTAssertEqual(presentation.setupRows.first?.shortNote,
                       "In Terminal, run: claude — then type /login. "
                           + "QuotaBar never signs in for you.")
    }

    /// The instruction is guidance for a stuck user, not decoration: a stack
    /// that is entirely signed in must not be told how to sign in.
    func testSetupRowsAreEmptyOnceEveryProviderReports() {
        let presentation = OverviewPresentation(
            snapshots: [
                snapshot(.claude, windows: [("5h", 12, 3_600, false)]),
                snapshot(.codex, windows: [("5h", 22, 3_600, false)]),
            ],
            providers: [.claude, .codex],
            now: now)

        XCTAssertTrue(presentation.setupRows.isEmpty)
    }
}
