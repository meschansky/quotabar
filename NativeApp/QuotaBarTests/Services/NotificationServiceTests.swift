import XCTest
@testable import QuotaBar

final class NotificationServiceTests: XCTestCase {

    private let planner = NotificationPlanning()
    private let now = Date(timeIntervalSince1970: 1_785_715_200)

    private func snapshot(_ provider: ProviderID, percent: Double, label: String = "5h",
                          approximate: Bool = false,
                          resetsIn: TimeInterval? = 2_700) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            windows: [UsageWindow(label: label, usedPercent: percent,
                                  resetsAt: resetsIn.map { now.addingTimeInterval($0) },
                                  approximate: approximate)],
            status: .ok, fetchedAt: now)
    }

    private func forecast(_ label: String = "5h", percent: Double,
                          state: ForecastState, emptyIn: TimeInterval? = 1_200,
                          resetsIn: TimeInterval? = 2_700) -> UsageForecast {
        UsageForecast(label: label, usedPercent: percent, rate: 30,
                      resetsAt: resetsIn.map { now.addingTimeInterval($0) },
                      state: state, emptyIn: emptyIn,
                      resetIn: resetsIn, sparePercent: nil,
                      leadTime: 1_500, safeRate: 10)
    }

    // MARK: - Running out

    func testAnUnsafeWindowAlertsOncePerPeriod() {
        var memory = NotificationPlanning.Memory()
        let snapshots = [snapshot(.claude, percent: 88)]
        let forecasts: [ProviderID: [UsageForecast]] =
            [.claude: [forecast(percent: 88, state: .unsafe)]]

        let first = planner.plan(snapshots: snapshots, forecasts: forecasts,
                                 advisor: AdvisorSummary(), memory: &memory, now: now)
        XCTAssertEqual(first.filter { $0.kind == .runningOut }.count, 1)

        let second = planner.plan(snapshots: snapshots, forecasts: forecasts,
                                  advisor: AdvisorSummary(), memory: &memory, now: now)
        XCTAssertTrue(second.filter { $0.kind == .runningOut }.isEmpty,
                      "the same period must not alert twice")
    }

    func testANewBillingPeriodRearmsTheAlert() {
        var memory = NotificationPlanning.Memory()
        _ = planner.plan(snapshots: [snapshot(.claude, percent: 88)],
                         forecasts: [.claude: [forecast(percent: 88, state: .unsafe)]],
                         advisor: AdvisorSummary(), memory: &memory, now: now)

        // Same window, new reset time: a different period entirely.
        let alerts = planner.plan(
            snapshots: [snapshot(.claude, percent: 91, resetsIn: 90_000)],
            forecasts: [.claude: [forecast(percent: 91, state: .unsafe,
                                           resetsIn: 90_000)]],
            advisor: AdvisorSummary(), memory: &memory, now: now)
        XCTAssertEqual(alerts.filter { $0.kind == .runningOut }.count, 1)
    }

    func testLeavingTheUnsafeStateRearmsTheAlert() {
        var memory = NotificationPlanning.Memory()
        let snapshots = [snapshot(.claude, percent: 88)]
        _ = planner.plan(snapshots: snapshots,
                         forecasts: [.claude: [forecast(percent: 88, state: .unsafe)]],
                         advisor: AdvisorSummary(), memory: &memory, now: now)
        _ = planner.plan(snapshots: snapshots,
                         forecasts: [.claude: [forecast(percent: 88, state: .tight)]],
                         advisor: AdvisorSummary(), memory: &memory, now: now)
        let again = planner.plan(snapshots: snapshots,
                                 forecasts: [.claude: [forecast(percent: 88,
                                                                state: .unsafe)]],
                                 advisor: AdvisorSummary(), memory: &memory, now: now)
        XCTAssertEqual(again.filter { $0.kind == .runningOut }.count, 1)
    }

    // MARK: - Threshold

    func testTheThresholdAlertRearmsOnlyAfterDroppingBelowEightyFive() {
        var memory = NotificationPlanning.Memory()
        func run(_ percent: Double) -> [NotificationPlanning.Alert] {
            planner.plan(snapshots: [snapshot(.claude, percent: percent)],
                         forecasts: [.claude: [forecast(percent: percent, state: .tight)]],
                         advisor: AdvisorSummary(), memory: &memory, now: now)
        }
        XCTAssertEqual(run(91).filter { $0.kind == .threshold }.count, 1)
        XCTAssertTrue(run(93).filter { $0.kind == .threshold }.isEmpty)
        // Dipping to 86 is wobble around the line, not a recovery.
        XCTAssertTrue(run(86).filter { $0.kind == .threshold }.isEmpty)
        XCTAssertTrue(run(92).filter { $0.kind == .threshold }.isEmpty)
        // Below 85 it re-arms.
        XCTAssertTrue(run(80).filter { $0.kind == .threshold }.isEmpty)
        XCTAssertEqual(run(92).filter { $0.kind == .threshold }.count, 1)
    }

    func testTheUsersOwnThresholdIsHonoured() {
        var memory = NotificationPlanning.Memory()
        let alerts = planner.plan(
            snapshots: [snapshot(.claude, percent: 72)],
            forecasts: [.claude: [forecast(percent: 72, state: .tight)]],
            advisor: AdvisorSummary(), memory: &memory, now: now, threshold: 70)
        XCTAssertEqual(alerts.filter { $0.kind == .threshold }.count, 1)
    }

    // MARK: - What must never alarm

    func testAnApproximateWindowNeverRaisesAnAlarm() {
        var memory = NotificationPlanning.Memory()
        let alerts = planner.plan(
            snapshots: [snapshot(.gemini, percent: 99, label: "~day",
                                 approximate: true)],
            forecasts: [.gemini: [forecast("~day", percent: 99, state: .unsafe)]],
            advisor: AdvisorSummary(), memory: &memory, now: now)
        XCTAssertTrue(alerts.isEmpty, "an inferred number must not wake anyone")
    }

    func testAWindowStillLearningNeverRaisesAnAlarm() {
        var memory = NotificationPlanning.Memory()
        let alerts = planner.plan(
            snapshots: [snapshot(.claude, percent: 99)],
            forecasts: [.claude: [forecast(percent: 99, state: .gathering,
                                           emptyIn: nil)]],
            advisor: AdvisorSummary(), memory: &memory, now: now)
        XCTAssertTrue(alerts.isEmpty)
    }

    func testAProviderWithNoUsableDataIsSkipped() {
        var memory = NotificationPlanning.Memory()
        let broken = UsageSnapshot(provider: .grok, windows: [], status: .error,
                                   detail: "no log", fetchedAt: now)
        let alerts = planner.plan(snapshots: [broken],
                                  forecasts: [.grok: [forecast(percent: 99,
                                                               state: .unsafe)]],
                                  advisor: AdvisorSummary(), memory: &memory, now: now)
        XCTAssertTrue(alerts.isEmpty)
    }

    // MARK: - Wording

    func testAlertBodiesNameTheProviderReasonResetAndFallback() {
        var memory = NotificationPlanning.Memory()
        var advisor = AdvisorSummary()
        advisor.ranked = [
            RankedProvider(provider: .claude, capacityHours: 0.4,
                           approximate: false, estimated: false),
            RankedProvider(provider: .codex, capacityHours: 9,
                           approximate: false, estimated: false),
        ]
        let alerts = planner.plan(
            snapshots: [snapshot(.claude, percent: 88)],
            forecasts: [.claude: [forecast(percent: 88, state: .unsafe)]],
            advisor: advisor, memory: &memory, now: now)

        let alert = try? XCTUnwrap(alerts.first { $0.kind == .runningOut })
        XCTAssertEqual(alert?.title, "Claude 5h at 88%")
        XCTAssertEqual(alert?.body.contains("Runs out in about 20m"), true)
        XCTAssertEqual(alert?.body.contains("Resets in 45m"), true)
        XCTAssertEqual(alert?.body.contains("Use Codex instead"), true)
    }

    func testAnApproximateProviderIsNeverOfferedAsTheFallback() {
        var memory = NotificationPlanning.Memory()
        var advisor = AdvisorSummary()
        advisor.ranked = [
            RankedProvider(provider: .gemini, capacityHours: 20,
                           approximate: true, estimated: true),
            RankedProvider(provider: .codex, capacityHours: 9,
                           approximate: false, estimated: false),
        ]
        let alerts = planner.plan(
            snapshots: [snapshot(.claude, percent: 88)],
            forecasts: [.claude: [forecast(percent: 88, state: .unsafe)]],
            advisor: advisor, memory: &memory, now: now)
        let body = alerts.first?.body ?? ""
        XCTAssertTrue(body.contains("Use Codex instead"), body)
        XCTAssertFalse(body.contains("Gemini"), body)
    }

    // MARK: - Switch suggestion

    private func advisor(best: ProviderID, previousReady: Bool) -> AdvisorSummary {
        var summary = AdvisorSummary()
        summary.taskSizes = [.quickFix: 1, .feature: 2, .longRun: 5]
        summary.ranked = [RankedProvider(provider: best, capacityHours: 9,
                                         approximate: false, estimated: false)]
        summary.readiness = [
            .claude: [.feature: previousReady ? .ready : .notReady],
            .codex: [.feature: .ready],
        ]
        return summary
    }

    func testTheSwitchSuggestionFiresOncePerDayWhenTheBestProviderChanges() {
        var memory = NotificationPlanning.Memory()
        let snapshots = [snapshot(.claude, percent: 20)]

        // First run only learns who the current best is.
        _ = planner.plan(snapshots: snapshots, forecasts: [:],
                         advisor: advisor(best: .claude, previousReady: true),
                         memory: &memory, now: now)
        XCTAssertEqual(memory.lastBest, .claude)

        let switched = planner.plan(snapshots: snapshots, forecasts: [:],
                                    advisor: advisor(best: .codex,
                                                     previousReady: false),
                                    memory: &memory, now: now)
        XCTAssertEqual(switched.filter { $0.kind == .switchProvider }.count, 1)
        XCTAssertEqual(switched.first?.body.contains("Codex"), true)

        // Same day, still switched: say nothing more.
        memory.lastBest = .claude
        let again = planner.plan(snapshots: snapshots, forecasts: [:],
                                 advisor: advisor(best: .codex, previousReady: false),
                                 memory: &memory, now: now)
        XCTAssertTrue(again.filter { $0.kind == .switchProvider }.isEmpty)
    }

    func testNoSwitchSuggestionWhileTheFormerBestCanStillFinishAFeature() {
        var memory = NotificationPlanning.Memory()
        _ = planner.plan(snapshots: [snapshot(.claude, percent: 20)], forecasts: [:],
                         advisor: advisor(best: .claude, previousReady: true),
                         memory: &memory, now: now)
        let alerts = planner.plan(snapshots: [snapshot(.claude, percent: 20)],
                                  forecasts: [:],
                                  advisor: advisor(best: .codex, previousReady: true),
                                  memory: &memory, now: now)
        XCTAssertTrue(alerts.filter { $0.kind == .switchProvider }.isEmpty)
    }

    func testNoSwitchSuggestionWhileTaskSizesAreStillBeingLearned() {
        var memory = NotificationPlanning.Memory()
        memory.lastBest = .claude
        var summary = advisor(best: .codex, previousReady: false)
        summary.taskSizes = nil
        let alerts = planner.plan(snapshots: [snapshot(.claude, percent: 20)],
                                  forecasts: [:], advisor: summary,
                                  memory: &memory, now: now)
        XCTAssertTrue(alerts.isEmpty)
    }

    // MARK: - Authorization

    @MainActor
    func testAuthorizationIsAskedForAtMostOnce() async {
        // A nil centre stands in for "notifications unavailable"; the service
        // must still not ask twice or crash.
        let service = NotificationService(center: nil)
        XCTAssertFalse(service.hasRequestedAuthorization)
        await service.requestAuthorizationIfNeeded()
        await service.requestAuthorizationIfNeeded()
        XCTAssertFalse(service.isAuthorized)
        await service.deliver([NotificationPlanning.Alert(
            id: "x", kind: .threshold, title: "t", body: "b")])
    }
}
