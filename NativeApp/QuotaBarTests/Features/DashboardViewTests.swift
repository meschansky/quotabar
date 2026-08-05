import SwiftUI
import XCTest
@testable import QuotaBar

/// Renders the dashboard shell and the Overview page offscreen: proves they
/// lay out with real data and no running app, the same check the README
/// snapshot uses.
@MainActor
final class DashboardViewTests: XCTestCase {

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

    private var snapshots: [UsageSnapshot] {
        [snapshot(.claude, windows: [("5h", 95, 45 * 60.0, false),
                                     ("week", 64, 4 * 86_400.0, false)]),
         snapshot(.codex, windows: [("5h", 12, 2 * 3_600.0, false)]),
         snapshot(.grok, windows: [("week", 34, 3 * 86_400.0, false)]),
         snapshot(.gemini, windows: [("~day", 41, 9 * 3_600.0, true)])]
    }

    private var advisor: AdvisorSummary {
        var summary = AdvisorSummary()
        summary.taskSizes = [.quickFix: 0.5, .feature: 2, .longRun: 8]
        summary.ranked = [
            RankedProvider(provider: .codex, capacityHours: 9,
                           approximate: false, estimated: false),
            RankedProvider(provider: .grok, capacityHours: 6,
                           approximate: false, estimated: false),
        ]
        summary.readiness = [.codex: [.quickFix: .ready, .feature: .ready,
                                      .longRun: .notReady]]
        return summary
    }

    private var menu: MenuBarPresentation {
        MenuBarPresentation(snapshots: snapshots, advisor: advisor,
                            threshold: 85, now: now)
    }

    private func overview(
        subscriptionRows: [SubscriptionRow] = []
    ) -> OverviewPresentation {
        OverviewPresentation(snapshots: snapshots, advisor: advisor,
                             threshold: 85, subscriptionRows: subscriptionRows,
                             now: now)
    }

    private var context: ContextPresentation {
        ContextPresentation(
            ledger: ContextLedger(items: [
                ContextItem(cli: .claude, kind: .instructions, name: "CLAUDE.md",
                            detail: "~/.claude/CLAUDE.md",
                            path: URL(fileURLWithPath: "/CLAUDE.md"),
                            alwaysTokens: 8_300, onInvokeTokens: 0,
                            enabled: true, scope: .global),
            ], scope: .global, measured: nil),
            evidence: nil, now: now)
    }

    private func dashboard(_ selection: DashboardSelection) -> some View {
        DashboardView(presentation: menu,
                      report: SubscriptionReportPresentation(rows: []),
                      context: context,
                      overview: overview(),
                      now: now,
                      selection: selection)
            .environment(\.colorScheme, .dark)
            .frame(width: 1_080, height: 700)
    }

    private func rendered(_ view: some View) -> CGImage? {
        ImageRenderer(content: view).cgImage
    }

    // MARK: - Shell

    func testEveryRailDestinationRenders() {
        for selection: DashboardSelection in [.overview, .planner, .continuity,
                                              .provider(.claude),
                                              .provider(.gemini), .report,
                                              .context] {
            XCTAssertNotNil(rendered(dashboard(selection)),
                            "\(selection) failed to lay out")
        }
    }

    func testTheDashboardDefaultsToOverview() {
        let view = DashboardView(presentation: menu,
                                 report: SubscriptionReportPresentation(rows: []),
                                 context: context,
                                 overview: overview(),
                                 now: now)
        XCTAssertEqual(view.selection, .overview)
    }

    func testDashboardRendersAnAddProviderStateWhenSelectionIsEmpty() {
        let emptyMenu = MenuBarPresentation(
            snapshots: [], enabledProviders: [], now: now)
        let emptyOverview = OverviewPresentation(
            snapshots: [], providers: [], now: now)
        let view = DashboardView(
            presentation: emptyMenu,
            report: SubscriptionReportPresentation(rows: []),
            context: context,
            overview: emptyOverview,
            now: now,
            enabledProviders: [])
            .environment(\.colorScheme, .dark)
            .frame(width: 1_080, height: 700)

        XCTAssertNotNil(rendered(view))
    }

    func testDashboardProviderManagementCallbacksAreWired() {
        var changes: [(ProviderID, Bool)] = []
        var primary: ProviderID?
        var checks = 0
        let view = DashboardView(
            presentation: menu,
            report: SubscriptionReportPresentation(rows: []),
            context: context,
            overview: overview(),
            now: now,
            onSetProviderEnabled: { changes.append(($0, $1)) },
            onSetPrimaryProvider: { primary = $0 },
            onCheckProvidersAgain: { checks += 1 })

        view.onSetProviderEnabled(.codex, false)
        view.onSetPrimaryProvider(.grok)
        view.onCheckProvidersAgain()
        XCTAssertEqual(changes.map(\.0), [.codex])
        XCTAssertEqual(changes.map(\.1), [false])
        XCTAssertEqual(primary, .grok)
        XCTAssertEqual(checks, 1)
    }

    // MARK: - Overview

    func testOverviewRenders() {
        XCTAssertNotNil(rendered(
            OverviewView(presentation: overview())
                .environment(\.colorScheme, .dark)
                .frame(width: 856, height: 700)))
    }

    /// A provider that cannot be read still gets a card — carrying its recovery
    /// instruction instead of a number.
    func testOverviewRendersARecoveryCardForAnUnreadableProvider() {
        let presentation = OverviewPresentation(
            snapshots: [snapshot(.codex, windows: [], status: .notConnected,
                                 detail: "codex CLI not found")],
            threshold: 85, now: now)
        let row = presentation.providerRows.first { $0.provider == .codex }
        XCTAssertEqual(row?.percentText, "—")
        XCTAssertEqual(row?.isUnavailable, true)
        XCTAssertEqual(row?.shortNote.isEmpty, false)
        XCTAssertNotNil(rendered(
            OverviewView(presentation: presentation)
                .environment(\.colorScheme, .dark)
                .frame(width: 856, height: 700)))
    }

    func testOverviewRendersWhileTheAdvisorIsStillLearning() {
        let presentation = OverviewPresentation(snapshots: snapshots,
                                                threshold: 85, now: now)
        XCTAssertTrue(presentation.isLearning)
        XCTAssertNil(presentation.banner)
        XCTAssertNotNil(rendered(
            OverviewView(presentation: presentation)
                .environment(\.colorScheme, .dark)
                .frame(width: 856, height: 700)))
    }

    // MARK: - Routing

    func testOverviewRoutesProviderCardsAndTheSubscriptionsLink() {
        var routed: [DashboardSelection] = []
        let view = OverviewView(presentation: overview(),
                                onSelectProvider: { routed.append(.provider($0)) },
                                onOpenReport: { routed.append(.report) })
        view.onSelectProvider(.codex)
        view.onOpenReport()
        XCTAssertEqual(routed, [.provider(.codex), .report])
    }

    // MARK: - Spend

    /// No configured price must never render as "$0".
    func testSpendFallsBackToTheSettingsHintWhenNoPriceIsConfigured() throws {
        let spend = try XCTUnwrap(overview().spend)
        XCTAssertNil(spend.totalMonthlyText)
        XCTAssertNil(spend.recoverableText)
        XCTAssertEqual(spend.fallbackText,
                       "Add your plan prices in Settings to see what each one costs you.")
    }

    func testSpendShowsTheConfiguredTotalAndRecoverableSaving() throws {
        let rows = [
            SubscriptionRow(provider: .claude, label: "week", periods: 3,
                            peak: 92, average: 71, verdict: .keep,
                            plan: "Max 5×", monthlyCost: 100, currency: "USD",
                            saving: nil),
            SubscriptionRow(provider: .grok, label: "week", periods: 2,
                            peak: 9, average: 4, verdict: .cancel,
                            plan: "SuperGrok", monthlyCost: 30, currency: "USD",
                            saving: 30),
        ]
        let spend = try XCTUnwrap(overview(subscriptionRows: rows).spend)
        XCTAssertEqual(spend.totalMonthlyText, "$130.00")
        XCTAssertEqual(spend.planCountText, "/mo across 2 plans")
        XCTAssertEqual(spend.recoverableText, "≈$30.00")
        XCTAssertNil(spend.fallbackText)
    }

    /// The rail, onboarding and the notification preview all draw `AppMark`;
    /// a renamed or missing icon asset would silently blank every one of them.
    func testAppMarkResolvesTheRealAppIcon() throws {
        let image = try XCTUnwrap(AppMark.image)
        XCTAssertGreaterThan(image.size.width, 0)
        XCTAssertGreaterThan(image.size.height, 0)
    }
}
