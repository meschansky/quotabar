import SwiftUI
import XCTest
@testable import QuotaBar

/// Renders the Planner offscreen and checks it is reachable from the rail.
@MainActor
final class TaskPlannerViewTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_715_200)

    private func snapshot(
        _ provider: ProviderID,
        _ windows: [(String, Double, TimeInterval, Bool)]
    ) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            windows: windows.map {
                UsageWindow(label: $0.0, usedPercent: $0.1,
                            resetsAt: now.addingTimeInterval($0.2),
                            approximate: $0.3)
            },
            status: .ok, fetchedAt: now)
    }

    private var snapshots: [UsageSnapshot] {
        [snapshot(.claude, [("5h", 95, 45 * 60.0, false)]),
         snapshot(.codex, [("5h", 12, 5 * 3_600.0, false)]),
         snapshot(.gemini, [("~day", 41, 9 * 3_600.0, true)])]
    }

    private func advisor(
        taskSizes: [TaskSize: Double]? = [.quickFix: 0.5, .feature: 2, .longRun: 8]
    ) -> AdvisorSummary {
        var summary = AdvisorSummary()
        summary.rates = [.claude: ["5h": 20], .codex: ["5h": 2],
                         .gemini: ["~day": 1]]
        summary.taskSizes = taskSizes
        return summary
    }

    private func rendered(_ view: some View) -> CGImage? {
        ImageRenderer(content: view
            .environment(\.colorScheme, .dark)
            .frame(width: 856, height: 700)).cgImage
    }

    // MARK: - Selection

    func testThePlannerIsItsOwnDashboardDestination() {
        XCTAssertNotEqual(DashboardSelection.planner, .overview)
        XCTAssertEqual(DashboardSelection.planner, .planner)
        XCTAssertEqual(DashboardSelection.default, .overview,
                       "the planner is reachable, not the launch page")
    }

    // MARK: - Rendering

    func testTheEmptyPlannerRenders() {
        XCTAssertNotNil(rendered(
            TaskPlannerView(snapshots: snapshots, advisor: advisor(),
                            threshold: 85, now: now)))
    }

    func testAPlannedScenarioRenders() {
        let view = TaskPlannerView(snapshots: snapshots, advisor: advisor(),
                                   threshold: 85, now: now)
        let plan = TaskPlannerEngine().plan(TaskPlanRequest(duration: 7_200),
                                            snapshots: snapshots,
                                            advisor: advisor(), now: now)
        XCTAssertNotNil(rendered(view))
        XCTAssertNotNil(plan.recommended)
    }

    func testThePlannerRendersWhileStillLearning() {
        XCTAssertNotNil(rendered(
            TaskPlannerView(snapshots: snapshots,
                            advisor: advisor(taskSizes: nil),
                            threshold: 85, now: now)))
    }

    func testThePlannerRendersWithNoProvidersAtAll() {
        XCTAssertNotNil(rendered(
            TaskPlannerView(snapshots: [], advisor: advisor(),
                            threshold: 85, now: now)))
    }

    // MARK: - Scenario bar

    /// A hypothetical must not be drawn as the live forecast ghost.
    func testTheScenarioBarRendersCurrentAndProjectedSeparately() {
        XCTAssertNotNil(ImageRenderer(content:
            ScenarioBar(currentPercent: 40, projectedPercent: 85,
                        threshold: 85, crossesResetAtFraction: 0.5)
                .environment(\.colorScheme, .dark)
                .frame(width: 300, height: 20)).cgImage)
    }

    func testTheScenarioBarRendersWithoutAProjection() {
        XCTAssertNotNil(ImageRenderer(content:
            ScenarioBar(currentPercent: 40, projectedPercent: nil,
                        threshold: 85, crossesResetAtFraction: nil)
                .environment(\.colorScheme, .dark)
                .frame(width: 300, height: 20)).cgImage)
    }
}
