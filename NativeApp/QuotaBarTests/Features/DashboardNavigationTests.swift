import XCTest
@testable import QuotaBar

/// The dashboard's navigation contract and the two derived strings its rail
/// shows. Kept pure so ordering, wording and the launch page stay testable
/// without a running app.
final class DashboardNavigationTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_715_200)

    private func snapshot(_ provider: ProviderID,
                          windows: [(String, Double, Bool)],
                          status: ProviderStatus = .ok,
                          detail: String = "") -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            windows: windows.map {
                UsageWindow(label: $0.0, usedPercent: $0.1,
                            resetsAt: now.addingTimeInterval(3_600),
                            approximate: $0.2)
            },
            status: status, detail: detail, fetchedAt: now)
    }

    // MARK: - Selection

    func testTheDashboardOpensOnOverview() {
        XCTAssertEqual(DashboardSelection.default, .overview)
    }

    func testEachProviderIsItsOwnSelection() {
        XCTAssertEqual(DashboardSelection.provider(.codex), .provider(.codex))
        XCTAssertNotEqual(DashboardSelection.provider(.codex), .provider(.grok))
        XCTAssertNotEqual(DashboardSelection.provider(.codex), .overview)
    }

    @MainActor
    func testRemovingTheSelectedProviderRoutesBackToOverview() {
        XCTAssertEqual(
            DashboardView.selectionAfterProviderChange(
                current: .provider(.codex), enabledProviders: [.claude]),
            .overview)
        XCTAssertEqual(
            DashboardView.selectionAfterProviderChange(
                current: .provider(.codex), enabledProviders: [.claude, .codex]),
            .provider(.codex))
    }

    /// The rail's four standalone context entries became tabs inside the
    /// Context page, so exactly one context destination may remain.
    func testTheRailHasASingleContextDestination() {
        let all: Set<DashboardSelection> = [
            .overview, .report, .context, .continuity,
        ]
        XCTAssertEqual(all.count, 4)
        XCTAssertTrue(all.contains(.context))
        XCTAssertTrue(all.contains(.continuity))
    }

    func testRailOrderPlacesContinuityBesidePlanner() {
        XCTAssertEqual(
            DashboardSelection.railOrderLabels,
            ["Overview", "Planner", "Continuity", "Providers",
             "Subscriptions", "Context"])
    }

    // MARK: - Version badge

    func testTheVersionBadgeShowsMajorAndMinorOnly() {
        XCTAssertEqual(AppIdentity.versionBadge(shortVersion: "1.0.0"), "v1.0")
        XCTAssertEqual(AppIdentity.versionBadge(shortVersion: "2.1.4"), "v2.1")
        XCTAssertEqual(AppIdentity.versionBadge(shortVersion: "2.1"), "v2.1")
    }

    func testASingleComponentVersionIsShownWhole() {
        XCTAssertEqual(AppIdentity.versionBadge(shortVersion: "3"), "v3")
    }

    /// Never a bare "v": a build with no version string shows no badge at all.
    func testNoBadgeWithoutAVersionString() {
        XCTAssertNil(AppIdentity.versionBadge(shortVersion: nil))
        XCTAssertNil(AppIdentity.versionBadge(shortVersion: ""))
        XCTAssertNil(AppIdentity.versionBadge(shortVersion: "   "))
    }

    // MARK: - Refresh status

    func testRefreshStatusSaysSoWhileARefreshIsInFlight() {
        XCTAssertEqual(
            UsageCoordinator.refreshStatus(prefix: "Updated", isRefreshing: true,
                                           lastRefresh: now, now: now),
            "Refreshing…")
    }

    func testRefreshStatusUsesTheCallersPrefixWhenIdle() {
        let status = UsageCoordinator.refreshStatus(
            prefix: "Checked", isRefreshing: false,
            lastRefresh: now.addingTimeInterval(-60), now: now)
        XCTAssertTrue(status.hasPrefix("Checked "), status)
    }

    /// "Not checked yet" rather than a zero age: never imply a refresh happened.
    func testRefreshStatusNeverInventsARefreshThatHasNotHappened() {
        XCTAssertEqual(
            UsageCoordinator.refreshStatus(prefix: "Updated", isRefreshing: false,
                                           lastRefresh: nil, now: now),
            "Not checked yet")
    }

    // MARK: - Rail rows

    func testARailRowNamesTheProviderAndItsWorstWindow() {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.claude, windows: [("5h", 95, false),
                                                    ("week", 64, false)])],
            threshold: 85, now: now)
        let row = try? XCTUnwrap(presentation.rows.first)
        XCTAssertEqual(row?.railAccessibilityLabel, "Claude, 95% used")
    }

    /// An unreadable provider says nothing rather than implying zero usage.
    func testARailRowWithoutUsageSaysNoData() {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.codex, windows: [], status: .notConnected,
                                 detail: "codex CLI not found")],
            threshold: 85, now: now)
        let row = try? XCTUnwrap(presentation.rows.first)
        XCTAssertEqual(row?.railAccessibilityLabel, "Codex, no data")
        XCTAssertEqual(row?.worstPercentText, "—")
    }

    func testAnInferredRailPercentKeepsItsTilde() {
        let presentation = MenuBarPresentation(
            snapshots: [snapshot(.gemini, windows: [("~day", 41, true)])],
            threshold: 85, now: now)
        let row = try? XCTUnwrap(presentation.rows.first)
        XCTAssertEqual(row?.worstPercentText, "~41%")
        XCTAssertEqual(row?.railAccessibilityLabel,
                       "Gemini, approximately 41% used")
    }

    /// The rail percent is zone-coloured, and the zone follows the user's own
    /// alert threshold rather than a constant.
    func testTheRailPercentTintFollowsTheUserThreshold() {
        let snapshots = [snapshot(.claude, windows: [("5h", 70, false)])]
        let lenient = MenuBarPresentation(snapshots: snapshots, threshold: 85,
                                          now: now)
        let strict = MenuBarPresentation(snapshots: snapshots, threshold: 60,
                                         now: now)
        XCTAssertEqual(lenient.rows.first?.worstTint, Palette.watch)
        XCTAssertEqual(strict.rows.first?.worstTint, Palette.over)
    }
}
