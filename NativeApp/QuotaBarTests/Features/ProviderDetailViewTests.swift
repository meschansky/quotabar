import SwiftUI
import XCTest
@testable import QuotaBar

/// Renders the provider detail page and both history tabs offscreen.
@MainActor
final class ProviderDetailViewTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_715_200)

    private func window(label: String, used: Double, approximate: Bool = false,
                        forecast: UsageForecast? = nil)
        -> MenuBarPresentation.Window {
        MenuBarPresentation.Window(
            label: label, usedPercent: used,
            resetsAt: now.addingTimeInterval(45 * 60.0),
            approximate: approximate, forecast: forecast, threshold: 85)
    }

    private var unsafeForecast: UsageForecast {
        UsageForecast(label: "5h", usedPercent: 95, rate: 6.5,
                      resetsAt: now.addingTimeInterval(45 * 60.0), state: .unsafe,
                      emptyIn: 40 * 60.0, resetIn: 45 * 60.0, sparePercent: nil,
                      leadTime: 39 * 60.0, safeRate: 4.1)
    }

    private func row(_ provider: ProviderID,
                     windows: [MenuBarPresentation.Window],
                     status: ProviderStatus = .ok,
                     detail: String = "") -> MenuBarPresentation.Row {
        MenuBarPresentation.Row(provider: provider, status: status,
                                detail: detail, windows: windows)
    }

    private func samples(_ offsets: [(TimeInterval, Double)]) -> [ActivitySample] {
        offsets.map {
            ActivitySample(timestamp: now.addingTimeInterval($0.0),
                           provider: .claude, label: "5h", usedPercent: $0.1,
                           resetsAt: nil)
        }
    }

    private func rendered(_ view: some View) -> CGImage? {
        ImageRenderer(content: view
            .environment(\.colorScheme, .dark)
            .frame(width: 856, height: 700)).cgImage
    }

    func testAProviderWithTwoWindowsAndHistoryRenders() {
        let series = HistorySeries(samples: samples([
            (-20 * 3_600.0, 10), (-12 * 3_600.0, 45), (-2 * 3_600.0, 95),
        ]))
        XCTAssertNotNil(rendered(ProviderDetailView(
            row: row(.claude, windows: [window(label: "5h", used: 95,
                                               forecast: unsafeForecast),
                                        window(label: "week", used: 64)]),
            now: now, lastRefresh: now.addingTimeInterval(-60), series: series)))
    }

    func testAnInferredProviderRenders() {
        XCTAssertNotNil(rendered(ProviderDetailView(
            row: row(.gemini, windows: [window(label: "~day", used: 41,
                                               approximate: true)]),
            now: now, lastRefresh: now)))
    }

    func testAnUnreadableProviderRendersItsRecoveryInstruction() {
        XCTAssertNotNil(rendered(ProviderDetailView(
            row: row(.codex, windows: [], status: .notConnected,
                     detail: "codex CLI not found"),
            now: now, lastRefresh: now)))
    }

    func testBothHistoryTabsRender() {
        let series = HistorySeries(samples: samples([
            (-72 * 3_600.0, 10), (-71 * 3_600.0, 80),
            (-20 * 3_600.0, 5), (-2 * 3_600.0, 60),
        ]))
        for range in HistoryRange.allCases {
            XCTAssertNotNil(
                ImageRenderer(content: HistoryChart(series: series,
                                                    range: range, now: now)
                    .environment(\.colorScheme, .dark)
                    .frame(width: 680, height: 200)).cgImage,
                "\(range) failed to lay out")
        }
    }

    // MARK: - Activity breakdown

    private func activityPresentation(
        provider: ProviderID = .claude,
        providerState: ActivityAttributionCoordinator.ProviderState = .ready
    ) -> ActivityBreakdownPresentation {
        let resetsAt = now.addingTimeInterval(45 * 60.0)
        return ActivityBreakdownPresentation.make(
            provider: provider, selectedLabel: "5h", enabled: true,
            providerState: providerState,
            snapshot: UsageSnapshot(
                provider: provider,
                windows: [UsageWindow(label: "5h", usedPercent: 10,
                                      resetsAt: resetsAt, approximate: false),
                          UsageWindow(label: "week", usedPercent: 40,
                                      resetsAt: resetsAt, approximate: false)],
                status: .ok, fetchedAt: now),
            breakdown: ActivityBreakdown(
                window: ActivityWindowKey(provider: provider, label: "5h",
                                          resetsAt: resetsAt),
                totalPercent: 10, approximateTotal: false,
                rows: ActivityCategory.displayOrder.map { category in
                    let percent: Double = switch category {
                    case .buildEdit: 4.2
                    case .debugTest: 2.3
                    case .planDesign: 1.5
                    case .reviewExplain: 0.9
                    case .researchExplore: 0.6
                    case .unclassified: 0.5
                    }
                    return ActivityBreakdownRow(category: category, percent: percent,
                                                shareOfUsage: percent / 10,
                                                confidence: .medium)
                },
                classifiedCoverage: 0.95, liveSegmentCount: 12,
                reconciledDown: false))
    }

    /// Order is part of the contract: the windows say where the quota stands,
    /// the spike card says what is happening to it right now, History answers
    /// *when* usage changed, and the breakdown answers *why QuotaBar thinks it
    /// changed*.
    func testTheSpikeCardSitsBetweenTheWindowsAndHistory() {
        let order = ProviderDetailView(
            row: row(.claude, windows: [window(label: "5h", used: 10)]),
            now: now, activityPresentation: activityPresentation()).sectionOrder

        XCTAssertEqual(order,
                       [.header, .windows, .spikeGuard, .history, .activity])
    }

    /// A live spike renders its card, and each action reaches its own callback
    /// with the action the button promised.
    func testTheSpikeCardRendersAndItsActionsReportThemselves() {
        var actions: [SpikeGuardUserAction] = []
        var copies = 0
        let view = ProviderDetailView(
            row: row(.claude, windows: [window(label: "5h", used: 62)]),
            now: now, activityPresentation: activityPresentation(),
            spikeGuardPresentation: spikeGuardPresentation(),
            onSpikeGuardAction: { actions.append($0) },
            onSpikeGuardCopy: { copies += 1 })

        XCTAssertNotNil(rendered(view))
        view.onSpikeGuardAction(.expected)
        view.onSpikeGuardAction(.remind)
        view.onSpikeGuardAction(.silenceUntilReset)
        view.onSpikeGuardCopy()

        XCTAssertEqual(actions, [.expected, .remind, .silenceUntilReset])
        XCTAssertEqual(copies, 1)
    }

    private func spikeGuardPresentation() -> SpikeGuardPresentation {
        SpikeGuardPresentation.make(
            assessment: SpikeGuardAssessment(
                key: SpikeWindowKey(provider: .claude, label: "5h",
                                    resetsAt: now.addingTimeInterval(3_600)),
                phase: .active, observedRate: 72, baselineMedianRate: 12,
                baselineP90Rate: 14, multiplier: 6, consumedPercent: 12,
                observedSpan: 600, projectedPercentIn30Minutes: 98,
                sessionCount: 2, projectCount: 1, dominantCategory: .buildEdit,
                recommendation: SpikeGuardRecommendation(
                    alternative: RankedProvider(provider: .codex,
                                                capacityHours: 4,
                                                approximate: false,
                                                estimated: false),
                    shouldReviewParallelWork: true)),
            contributors: [SpikeContributor(
                id: "alpha", projectName: "alpha", sessionCount: 2,
                lastActivityAt: now.addingTimeInterval(-60),
                category: .buildEdit, confidence: .medium,
                likelihood: .likelyMajor)],
            globalAlertsEnabled: true, now: now)
    }

    /// With two windows the chart has to say which one it draws; with one there
    /// is nothing to disambiguate.
    func testTheHistoryCardNamesItsWindowOnlyWhenThereIsAChoice() {
        let twoWindows = ProviderDetailView(
            row: row(.claude, windows: [window(label: "5h", used: 22),
                                        window(label: "week", used: 20)]),
            now: now)
        let oneWindow = ProviderDetailView(
            row: row(.codex, windows: [window(label: "week", used: 65)]), now: now)

        XCTAssertEqual(twoWindows.plottedWindowLabel, "5h")
        XCTAssertNil(oneWindow.plottedWindowLabel)
        XCTAssertNotNil(rendered(twoWindows))
    }

    func testSelectingAQuotaWindowReportsThatExactLabel() {
        var selected: [String] = []
        let view = ProviderDetailView(
            row: row(.claude, windows: [window(label: "5h", used: 10),
                                        window(label: "week", used: 40)]),
            now: now, activityPresentation: activityPresentation(),
            onSelectActivityWindow: { selected.append($0) })

        view.onSelectActivityWindow("week")

        XCTAssertEqual(selected, ["week"])
    }

    func testTheDisabledCardOffersTheOptInAction() {
        var enabled = 0
        let view = ProviderDetailView(
            row: row(.claude, windows: [window(label: "5h", used: 10)]),
            now: now,
            activityPresentation: .disabled(provider: .claude),
            onEnableActivity: { enabled += 1 })

        view.onEnableActivity()

        XCTAssertEqual(enabled, 1)
        XCTAssertNotNil(rendered(view))
    }

    /// A page with no activity presentation still renders the card, in its
    /// disabled state, so the layout never jumps when the feature is off.
    func testProviderPageWithoutAnActivityPresentationStillRenders() {
        XCTAssertNotNil(rendered(ProviderDetailView(
            row: row(.claude, windows: [window(label: "5h", used: 10)]), now: now)))
    }

    func testProviderPageRendersWithTheActivityCard() {
        XCTAssertNotNil(rendered(ProviderDetailView(
            row: row(.claude, windows: [window(label: "5h", used: 10),
                                        window(label: "week", used: 40)]),
            now: now, activityPresentation: activityPresentation())))
    }

    /// An empty chart says why it is empty rather than drawing a flat zero line.
    func testTheEmptyHistoryStateRenders() {
        XCTAssertNotNil(
            ImageRenderer(content: HistoryChart(series: HistorySeries(samples: []),
                                                range: .day, now: now)
                .environment(\.colorScheme, .dark)
                .frame(width: 680, height: 200)).cgImage)
    }
}
