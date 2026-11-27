import XCTest
@testable import QuotaBar

final class MenuBarPresentationTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_715_200)

    private func snapshot(_ provider: ProviderID, _ percent: Double,
                          label: String = "5h", status: ProviderStatus = .ok,
                          detail: String = "", approximate: Bool = false,
                          resetsIn: TimeInterval? = 3_600) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            windows: status == .ok || status == .stale
                ? [UsageWindow(label: label, usedPercent: percent,
                               resetsAt: resetsIn.map { now.addingTimeInterval($0) },
                               approximate: approximate)]
                : [],
            status: status, detail: detail, fetchedAt: now)
    }

    private func forecast(label: String = "5h",
                          usedPercent: Double = 90,
                          rate: Double? = 30,
                          state: ForecastState,
                          emptyIn: TimeInterval? = nil,
                          resetIn: TimeInterval? = nil,
                          sparePercent: Double? = nil,
                          leadTime: TimeInterval? = nil) -> UsageForecast {
        UsageForecast(label: label, usedPercent: usedPercent, rate: rate, resetsAt: nil,
                      state: state, emptyIn: emptyIn, resetIn: resetIn,
                      sparePercent: sparePercent, leadTime: leadTime, safeRate: nil)
    }

    // MARK: - Title

    func testTheWorstActiveWindowIsWhatIsShown() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.claude, 41), snapshot(.codex, 77), snapshot(.grok, 12),
        ], now: now)
        XCTAssertEqual(presentation.title, "77%")
    }

    func testApproximateWorstWindowKeepsItsInferenceMarkerInTheTitle() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.gemini, 41, label: "~day", approximate: true),
        ], now: now)
        XCTAssertEqual(presentation.title, "~41%")
        XCTAssertEqual(presentation.accessibilityLabel,
                       "QuotaBar, approximately 41 percent used")
    }

    func testAWindowOnADisconnectedProviderIsNotCounted() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.claude, 41),
            snapshot(.codex, 0, status: .notConnected, detail: "codex CLI not found"),
        ], now: now)
        XCTAssertEqual(presentation.title, "41%")
    }

    func testColourFollowsTheReferenceThresholds() {
        XCTAssertEqual(MenuBarPresentation(snapshots: [snapshot(.claude, 59.4)],
                                           now: now).tint, .calm)
        XCTAssertEqual(MenuBarPresentation(snapshots: [snapshot(.claude, 60)],
                                           now: now).tint, .caution)
        XCTAssertEqual(MenuBarPresentation(snapshots: [snapshot(.claude, 89.9)],
                                           now: now).tint, .caution)
        XCTAssertEqual(MenuBarPresentation(snapshots: [snapshot(.claude, 90)],
                                           now: now).tint, .critical)
    }

    func testMovingTheThresholdMovesTheCriticalBoundary() {
        let snapshots = [snapshot(.claude, 72)]
        XCTAssertEqual(MenuBarPresentation(snapshots: snapshots, threshold: 75,
                                           now: now).tint, .caution)
        XCTAssertEqual(MenuBarPresentation(snapshots: snapshots, threshold: 70,
                                           now: now).tint, .critical)
    }

    func testAnUnsafeForecastTurnsTheTitleCriticalEvenAtLowUsage() {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.claude, 62)],
            forecasts: [.claude: [forecast(usedPercent: 62, state: .unsafe)]],
            now: now)
        XCTAssertEqual(presentation.tint, .critical)
        XCTAssertEqual(presentation.accessibilityLabel,
                       "QuotaBar, 62 percent used, running out before reset")
    }

    func testUnsafeApproximateForecastCannotPromoteTheMenuBarWarning() {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.gemini, 62, label: "~day", approximate: true)],
            forecasts: [.gemini: [forecast(label: "~day", usedPercent: 62,
                                                 state: .unsafe)]],
            now: now)
        XCTAssertEqual(presentation.title, "~62%")
        XCTAssertEqual(presentation.tint, .caution)
        XCTAssertEqual(presentation.accessibilityLabel,
                       "QuotaBar, approximately 62 percent used")
    }

    func testEveryProviderFailingShowsAnEmDashRatherThanZero() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.claude, 0, status: .error, detail: "not signed in to Claude Code"),
            snapshot(.codex, 0, status: .notConnected, detail: "codex CLI not found"),
        ], now: now)
        XCTAssertEqual(presentation.title, "—")
        XCTAssertEqual(presentation.tint, .unavailable)
        XCTAssertEqual(presentation.accessibilityLabel, "QuotaBar, no data")
    }

    func testTheTitleIsAlwaysLabelledForVoiceOver() {
        let presentation = MenuBarPresentation(snapshots: [snapshot(.claude, 41)],
                                               now: now)
        XCTAssertEqual(presentation.accessibilityLabel,
                       "QuotaBar, 41 percent used")
    }

    // MARK: - Rows

    func testRowsKeepAStableOrderRegardlessOfInputOrder() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.gemini, 5), snapshot(.grok, 5),
            snapshot(.codex, 5), snapshot(.claude, 5), snapshot(.opendesign, 5),
        ], now: now)
        XCTAssertEqual(presentation.rows.map(\.provider),
                       ProviderCatalog.usageSupportedIDs)
        XCTAssertEqual(presentation.rows.map(\.name),
                       ["Claude", "Codex", "Grok", "Gemini", "OpenDesign"])
    }

    func testDisabledProvidersAreExcludedFromRowsAndRecommendationsImmediately() {
        let advisor = AdvisorSummary(
            taskSizes: [.feature: 2],
            ranked: [
                RankedProvider(provider: .codex, capacityHours: 8,
                               approximate: false, estimated: false),
                RankedProvider(provider: .claude, capacityHours: 4,
                               approximate: false, estimated: false),
            ],
            readiness: [.claude: [.feature: .ready]])
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.claude, 20), snapshot(.codex, 10)],
            advisor: advisor, enabledProviders: [.claude], now: now)

        XCTAssertEqual(presentation.rows.map(\.provider), [.claude])
        XCTAssertEqual(presentation.recommendation?.provider, .claude)
        XCTAssertNil(presentation.recommendation?.fallback)
    }

    func testStaleRowsCarryTheirAgeExplicitly() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.claude, 55, status: .stale, detail: "stale 12m"),
        ], now: now)
        XCTAssertEqual(presentation.rows.first?.status, .stale)
        XCTAssertEqual(presentation.rows.first?.detail, "stale 12m")
    }

    func testApproximateWindowsSaySoInTheNumberItself() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.gemini, 30, label: "~day", approximate: true),
        ], now: now)
        let window = presentation.rows.first?.windows.first
        XCTAssertEqual(window?.percentText, "~30%")
        XCTAssertTrue(window?.approximate ?? false)
    }

    func testAnExactWindowHasNoApproximationMarker() {
        let presentation = MenuBarPresentation(snapshots: [snapshot(.claude, 30)],
                                               now: now)
        XCTAssertEqual(presentation.rows.first?.windows.first?.percentText, "30%")
    }

    func testAnUnavailableRowShowsItsReasonAndNoWindows() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.codex, 0, status: .notConnected, detail: "codex CLI not found"),
        ], now: now)
        let row = try? XCTUnwrap(presentation.rows.first)
        XCTAssertTrue(row?.isUnavailable ?? false)
        XCTAssertEqual(row?.detail, "codex CLI not found")
    }

    func testCountdownsKeepPopoverAndDashboardWordingDistinct() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.claude, 40, resetsIn: 5_400),
        ], now: now)
        let window = presentation.rows.first?.windows.first
        XCTAssertEqual(window?.countdown(at: now, style: .popover), "in 1h 30m")
        XCTAssertEqual(window?.countdown(at: now, style: .dashboard),
                       "resets in 1h 30m")

        let past = MenuBarPresentation(snapshots: [snapshot(.claude, 40, resetsIn: -60)],
                                       now: now)
        XCTAssertEqual(past.rows.first?.windows.first?
            .countdown(at: now, style: .popover), "resetting")

        let never = MenuBarPresentation(snapshots: [snapshot(.claude, 40, resetsIn: nil)],
                                        now: now)
        XCTAssertNil(never.rows.first?.windows.first?
            .countdown(at: now, style: .popover))
    }

    func testProviderWorstPercentAndTintUseTheLiveThreshold() throws {
        let presentation = MenuBarPresentation(snapshots: [
            UsageSnapshot(
                provider: .claude,
                windows: [
                    UsageWindow(label: "5h", usedPercent: 61, resetsAt: nil,
                                approximate: false),
                    UsageWindow(label: "week", usedPercent: 72, resetsAt: nil,
                                approximate: false),
                ],
                status: .ok, fetchedAt: now),
        ], threshold: 70, now: now)
        let row = try XCTUnwrap(presentation.rows.first)

        XCTAssertEqual(row.worstPercentText, "72%")
        XCTAssertEqual(row.worstTint, Palette.over)
    }

    // MARK: - Forecast presentation

    private func presentedWindow(percent: Double = 55,
                                 approximate: Bool = false,
                                 forecast value: UsageForecast) throws
        -> MenuBarPresentation.Window {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(approximate ? .gemini : .claude, percent,
                                 label: value.label, approximate: approximate)],
            forecasts: [approximate ? .gemini : .claude: [value]], now: now)
        return try XCTUnwrap(presentation.rows.first?.windows.first)
    }

    func testUnsafeForecastNamesEmptyTimeAndLeadTimeInCriticalTint() throws {
        let window = try presentedWindow(forecast: forecast(
            state: .unsafe, emptyIn: 40 * 60.0, resetIn: 79 * 60.0,
            leadTime: 39 * 60.0))
        XCTAssertEqual(window.noteText, "Empty in ~40m — 39m before reset")
        XCTAssertEqual(window.noteTint, Palette.over)
    }

    func testTightForecastNamesOnlyEmptyTimeInWatchTint() throws {
        let window = try presentedWindow(forecast: forecast(
            state: .tight, emptyIn: 40 * 60.0))
        XCTAssertEqual(window.noteText, "Empty in ~40m")
        XCTAssertEqual(window.noteTint, Palette.watch)
    }

    func testSafeBurningForecastNamesSpareCapacityInTertiaryTint() throws {
        let window = try presentedWindow(forecast: forecast(
            rate: 1.2, state: .safe, sparePercent: 12.4))
        XCTAssertEqual(window.noteText, "On pace · 12% spare at reset")
        XCTAssertEqual(window.noteTint, Palette.tertiary)
    }

    func testSafeIdleForecastSaysThereIsNoMeaningfulBurn() throws {
        let window = try presentedWindow(forecast: forecast(
            rate: 0.04, state: .safe, sparePercent: 45))
        XCTAssertEqual(window.noteText, "No meaningful burn")
        XCTAssertEqual(window.noteTint, Palette.tertiary)
    }

    func testGatheringForecastUsesTheExactLearningCopy() throws {
        let window = try presentedWindow(forecast: forecast(
            rate: nil, state: .gathering))
        XCTAssertEqual(window.noteText, "Gathering data…")
        XCTAssertEqual(window.noteTint, Palette.faint)
    }

    func testApproximateWindowOverridesForecastAndSuppressesProjection() throws {
        let window = try presentedWindow(
            percent: 41, approximate: true,
            forecast: forecast(label: "~day", usedPercent: 41, rate: 12,
                               state: .unsafe, emptyIn: 900, resetIn: 3_600,
                               leadTime: 2_700))
        XCTAssertEqual(window.noteText,
                       "Estimated — no forecast on inferred numbers")
        XCTAssertEqual(window.noteTint, Palette.faint)
        XCTAssertNil(window.projectedPercent)
    }

    func testMeasuredWindowExposesProjectedPercentToTheCapacityBar() throws {
        let window = try presentedWindow(
            percent: 40,
            forecast: forecast(usedPercent: 40, rate: 6.5, state: .safe,
                               resetIn: 7_200, sparePercent: 47))
        XCTAssertEqual(window.projectedPercent, 53)
    }

    // MARK: - Advisor

    private func advisor(withSizes: Bool) -> AdvisorSummary {
        var summary = AdvisorSummary()
        summary.ranked = [
            RankedProvider(provider: .codex, capacityHours: 9.5,
                           approximate: false, estimated: true),
            RankedProvider(provider: .grok, capacityHours: 6,
                           approximate: false, estimated: false),
        ]
        if withSizes {
            summary.taskSizes = [.quickFix: 1, .feature: 2.5, .longRun: 5]
            summary.readiness = [.codex: [.quickFix: .ready, .feature: .ready,
                                          .longRun: .notReady]]
        }
        return summary
    }

    func testRecommendationAndReadinessAreHiddenWhileStillLearning() {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.codex, 20)],
            advisor: AdvisorSummary(), now: now)
        XCTAssertNil(presentation.recommendation)
        XCTAssertNil(presentation.readinessSummary)
        XCTAssertTrue(presentation.isLearning)
    }

    func testReadinessIsWithheldUntilTaskSizesAreLearnedEvenIfRankingExists() {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.codex, 20)],
            advisor: advisor(withSizes: false), now: now)
        XCTAssertNotNil(presentation.recommendation, "ranking needs no task sizes")
        XCTAssertNil(presentation.readinessSummary)
        XCTAssertTrue(presentation.isLearning)
    }

    func testRecommendationNamesTheFallbackAndDisclosesEstimates() {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.codex, 20)],
            advisor: advisor(withSizes: true), now: now)
        let recommendation = try? XCTUnwrap(presentation.recommendation)
        XCTAssertEqual(recommendation?.provider, .codex)
        XCTAssertEqual(recommendation?.fallback, .grok)
        XCTAssertEqual(recommendation?.summary,
                       "Use Codex now (≈9h 30m) (est.) · fallback Grok (≈6h)")
        XCTAssertFalse(presentation.isLearning)
    }

    func testReadinessSummaryMarksEachTaskSize() {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.codex, 20)],
            advisor: advisor(withSizes: true), now: now)
        XCTAssertEqual(presentation.readinessSummary,
                       "Ready for: quick fix ✓ · feature ✓ · long run ✗")
    }

    func testReadinessChipsKeepTaskSizeOrderAndTriStateValues() {
        var summary = advisor(withSizes: true)
        summary.readiness[.codex] = [
            .longRun: .unknown, .quickFix: .notReady, .feature: .ready,
        ]
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.codex, 20)], advisor: summary, now: now)
        XCTAssertEqual(presentation.readinessChips.map(\.0),
                       [.quickFix, .feature, .longRun])
        XCTAssertEqual(presentation.readinessChips.map(\.1),
                       [.notReady, .ready, .unknown])
    }

    func testPopoverReadinessChipsUseExactMarksAndTaskSizeOrder() {
        var summary = advisor(withSizes: true)
        summary.readiness[.codex] = [
            .longRun: .unknown, .quickFix: .notReady, .feature: .ready,
        ]
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.codex, 20)], advisor: summary, now: now)

        XCTAssertEqual(presentation.popoverReadinessChips.map(\.label),
                       ["quick fix ✕", "feature ✓", "long run ?"])
        XCTAssertEqual(presentation.popoverReadinessChips.map(\.readiness),
                       [.notReady, .ready, .unknown])
    }

    func testAdvisorCardIsHiddenAfterLearningWhenNoRecommendationExists() {
        var summary = AdvisorSummary()
        summary.taskSizes = [.quickFix: 1, .feature: 2.5, .longRun: 5]
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.codex, 20)], advisor: summary, now: now)

        XCTAssertFalse(presentation.showsAdvisorCard)
    }

    // MARK: - Empty state

    func testEmptyRowsMapEveryConnectionStateAndKeepProviderOrder() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.claude, 0, status: .error, detail: "expired session"),
            snapshot(.codex, 0, status: .notConnected,
                     detail: "codex detail fallback"),
            snapshot(.grok, 0, status: .error, detail: "grok detail fallback"),
            snapshot(.gemini, 12, label: "~day", approximate: true),
        ], now: now)
        let rows = presentation.emptyRows(connectionStates: [
            .claude: .needsLogin("expired"),
            .codex: .notInstalled,
            .grok: .unavailable("empty log"),
            .gemini: .connected,
        ])

        XCTAssertEqual(rows.map(\.provider), [.claude, .codex, .grok])
        XCTAssertEqual(rows.map(\.statusText),
                       ["Needs login", "Not installed", "Unavailable"])
        XCTAssertEqual(rows.map(\.statusTint),
                       [Palette.watch, Palette.tertiary, Palette.watch])
        XCTAssertEqual(rows.map(\.statusFillOpacity), [0.13, 0.07, 0.13])
        XCTAssertEqual(rows.map(\.hint), [
            "In Terminal, run: claude — then type /login. "
                + "QuotaBar never signs in for you.",
            "In Terminal, run: codex — and sign in there. Its usage comes "
                + "from the session log it writes.",
            "In Terminal, run: grok — and sign in there. Its usage comes "
                + "from the billing log it writes.",
        ])
    }

    func testEmptyRowHintFallsBackToSnapshotDetailWhenRecoveryHasNoCopy() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.claude, 0, status: .error, detail: "snapshot fallback"),
        ], now: now)

        XCTAssertEqual(
            presentation.emptyHint(provider: .claude,
                                   state: .connected,
                                   snapshotDetail: "snapshot fallback"),
            "snapshot fallback")
    }

    func testConnectedProviderWithFailedFetchAppearsUsingSnapshotDetail() {
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.claude, 0, status: .error,
                     detail: "usage endpoint returned 503"),
            snapshot(.codex, 20),
            snapshot(.grok, 0, status: .error,
                     detail: "grok detail fallback"),
        ], now: now)

        let rows = presentation.emptyRows(connectionStates: [
            .claude: .connected,
            .codex: .connected,
            .grok: .unavailable("empty log"),
        ])

        XCTAssertEqual(rows.map(\.provider), [.claude, .grok])
        XCTAssertEqual(rows.map(\.statusText), ["Unavailable", "Unavailable"])
        XCTAssertEqual(rows.first?.hint, "usage endpoint returned 503")
        XCTAssertEqual(rows.last?.hint,
                       "In Terminal, run: grok — and sign in there. Its usage "
                           + "comes from the billing log it writes.")
    }

    // MARK: - Menu-bar item

    func testMenuBarItemConfigurationCoversEveryDisplayMode() {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.claude, 72)], threshold: 70, now: now)

        let both = presentation.menuBarItem(mode: .iconAndPercent)
        XCTAssertTrue(both.showsIcon)
        XCTAssertTrue(both.showsPercent)
        XCTAssertEqual(both.text, "72%")
        XCTAssertEqual(both.iconTint, Palette.over)
        XCTAssertEqual(both.textTint, Palette.over)
        XCTAssertTrue(both.hasCriticalBackground)

        let icon = presentation.menuBarItem(mode: .icon)
        XCTAssertTrue(icon.showsIcon)
        XCTAssertFalse(icon.showsPercent)
        XCTAssertTrue(icon.hasCriticalBackground)

        let percent = presentation.menuBarItem(mode: .percent)
        XCTAssertFalse(percent.showsIcon)
        XCTAssertTrue(percent.showsPercent)
        XCTAssertTrue(percent.hasCriticalBackground)
    }

    func testMenuBarItemConfigurationMapsAllFourVisualStates() {
        let calm = MenuBarPresentation(snapshots: [snapshot(.claude, 41)], now: now)
            .menuBarItem(mode: .iconAndPercent)
        XCTAssertEqual(calm.iconTint, Palette.foreground)
        XCTAssertEqual(calm.iconOpacity, 0.9)
        XCTAssertEqual(calm.textTint, Palette.foreground)
        XCTAssertEqual(calm.textOpacity, 0.9)
        XCTAssertFalse(calm.hasCriticalBackground)

        let caution = MenuBarPresentation(snapshots: [snapshot(.claude, 72)], now: now)
            .menuBarItem(mode: .iconAndPercent)
        XCTAssertEqual(caution.iconTint, Palette.watch)
        XCTAssertEqual(caution.textTint, Palette.watch)
        XCTAssertFalse(caution.hasCriticalBackground)

        let critical = MenuBarPresentation(snapshots: [snapshot(.claude, 90)], now: now)
            .menuBarItem(mode: .iconAndPercent)
        XCTAssertEqual(critical.iconTint, Palette.over)
        XCTAssertEqual(critical.textTint, Palette.over)
        XCTAssertTrue(critical.hasCriticalBackground)

        let unavailable = MenuBarPresentation(snapshots: [], now: now)
            .menuBarItem(mode: .iconAndPercent)
        XCTAssertEqual(unavailable.iconTint, Palette.foreground)
        XCTAssertEqual(unavailable.iconOpacity, 0.4)
        XCTAssertEqual(unavailable.textTint, Palette.tertiary)
        XCTAssertFalse(unavailable.hasCriticalBackground)
    }

    func testMenuBarItemConfigurationHasNoWarningSuffixAndNoDataIsNotZero() {
        let warning = MenuBarPresentation(
            snapshots: [snapshot(.claude, 62)],
            forecasts: [.claude: [forecast(usedPercent: 62, state: .unsafe)]],
            now: now).menuBarItem(mode: .iconAndPercent)
        XCTAssertEqual(warning.text, "62%")
        XCTAssertFalse(warning.text.contains("!"))
        XCTAssertTrue(warning.hasCriticalBackground)

        let unavailable = MenuBarPresentation(snapshots: [], now: now)
            .menuBarItem(mode: .iconAndPercent)
        XCTAssertEqual(unavailable.text, "—")
        XCTAssertEqual(unavailable.iconTint, Palette.foreground)
        XCTAssertEqual(unavailable.iconOpacity, 0.4)
        XCTAssertEqual(unavailable.textTint, Palette.tertiary)
        XCTAssertFalse(unavailable.hasCriticalBackground)
    }

    /// Only the amber and red states carry meaning in their colour. The calm
    /// and no-data items are near-white, so they must stay template-rendered or
    /// they disappear into a light menu bar.
    func testOnlyWarningStatesAskToKeepTheirOwnColour() {
        func item(_ percent: Double) -> MenuBarPresentation.MenuBarItem {
            MenuBarPresentation(snapshots: [snapshot(.claude, percent)], now: now)
                .menuBarItem(mode: .iconAndPercent)
        }
        XCTAssertFalse(item(41).usesSemanticColour)
        XCTAssertTrue(item(72).usesSemanticColour)
        XCTAssertTrue(item(90).usesSemanticColour)
        XCTAssertFalse(MenuBarPresentation(snapshots: [], now: now)
            .menuBarItem(mode: .iconAndPercent).usesSemanticColour)
    }

    // MARK: - Accessibility

    func testWindowAccessibilityIncludesSpokenNameForecastAndPopoverCountdown() throws {
        let window = try presentedWindow(forecast: forecast(
            state: .unsafe, emptyIn: 40 * 60.0, resetIn: 79 * 60.0,
            leadTime: 39 * 60.0))
        XCTAssertEqual(window.accessibilityLabel(provider: .claude, now: now),
                       "Claude, 5-hour window, 55% used, "
                       + "Empty in ~40m — 39m before reset, in 1h")
    }

    func testApproximateWindowAccessibilityDisclosesEstimate() throws {
        let window = try presentedWindow(
            percent: 41, approximate: true,
            forecast: forecast(label: "~day", usedPercent: 41,
                               state: .gathering))
        XCTAssertTrue(window.accessibilityLabel(provider: .gemini, now: now)
            .contains("approximately 41% used"))
        XCTAssertTrue(window.accessibilityLabel(provider: .gemini, now: now)
            .contains("Estimated — no forecast on inferred numbers"))
    }

    func testRecommendationExposesSplitPopoverAndOverviewWording() throws {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.codex, 20)],
            advisor: advisor(withSizes: true), now: now)
        let recommendation = try XCTUnwrap(presentation.recommendation)
        XCTAssertEqual(recommendation.headline, "Use Codex now")
        XCTAssertEqual(recommendation.capacityChip,
                       "≈9h 30m left at your pace (est.)")
        XCTAssertEqual(recommendation.overviewCapacityChip,
                       "≈9h 30m of your typical work (est.)")
        XCTAssertEqual(recommendation.fallbackLine,
                       "Fallback Grok ≈6h · from your typical session lengths")
    }

    func testCapacityFormatting() {
        typealias Recommendation = MenuBarPresentation.Recommendation
        XCTAssertEqual(Recommendation.hours(0.5), "30m")
        XCTAssertEqual(Recommendation.hours(1), "1h")
        XCTAssertEqual(Recommendation.hours(9.5), "9h 30m")
        XCTAssertEqual(Recommendation.hours(200), "8d+")
    }

    func testAnApproximateRecommendationSaysSo() {
        var summary = AdvisorSummary()
        summary.ranked = [RankedProvider(provider: .gemini, capacityHours: 11,
                                         approximate: true, estimated: true)]
        let presentation = MenuBarPresentation(snapshots: [
            snapshot(.gemini, 20, label: "~day", approximate: true),
        ], advisor: summary, now: now)
        XCTAssertEqual(presentation.recommendation?.summary,
                       "Use Gemini now (≈11h) (approx, est.)")
    }

    func testCompatibilitySummaryDisclosesAnInferredFallback() {
        var summary = AdvisorSummary()
        summary.ranked = [
            RankedProvider(provider: .codex, capacityHours: 9,
                           approximate: false, estimated: false),
            RankedProvider(provider: .gemini, capacityHours: 6,
                           approximate: true, estimated: true),
        ]
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.codex, 20)], advisor: summary, now: now)
        XCTAssertEqual(presentation.recommendation?.summary,
                       "Use Codex now (≈9h) · fallback Gemini (≈6h) (approx, est.)")
    }

    // MARK: - Spike Guard placement

    /// The popover is a glance. Only a live event earns space there; the quiet
    /// states are stated on the provider page, where someone went looking.
    ///
    /// `@MainActor` because `showsInPopover` is a static on a SwiftUI `View`,
    /// so it inherits that view's main-actor isolation. Xcode 26 allows the
    /// call from a nonisolated test; the macOS 15 toolchain CI runs rejects it,
    /// which is why this compiled locally and broke the build.
    /// `DashboardNavigationTests` annotates its equivalent test the same way.
    @MainActor
    func testOnlyALiveSpikeReachesThePopover() {
        XCTAssertTrue(MenuBarView.showsInPopover(.active))
        XCTAssertTrue(MenuBarView.showsInPopover(.cooldown))
        for state in [SpikeGuardPresentation.State.hidden, .warmingUp, .watching,
                      .unavailable] {
            XCTAssertFalse(MenuBarView.showsInPopover(state), "\(state)")
        }
    }
}
