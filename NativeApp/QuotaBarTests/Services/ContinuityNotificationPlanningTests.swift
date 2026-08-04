import XCTest
@testable import QuotaBar

final class ContinuityNotificationPlanningTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_840_000)

    private func suggestion(
        session: String = "s1",
        target: ProviderID = .codex,
        reason: ContinuityReason = .cannotFitTypicalFeature
    ) -> ContinuitySuggestion {
        ContinuitySuggestion(
            sessionID: ContinuityFingerprint.make([session]),
            source: .claude, target: target,
            targetCapacityHours: 7.8, targetRateEstimated: false,
            reason: reason)
    }

    func testFirstSuggestionFiresWithExactBody() {
        let s = suggestion()
        let result = ContinuityNotificationPlanning.plan(
            suggestion: s, continuityEnabled: true,
            continuityAlertsEnabled: true, globalAlertsEnabled: true,
            memory: ContinuityAlertMemory(), now: now)
        XCTAssertEqual(
            result.alert?.body,
            "Claude may not have room for a typical feature. Codex has about 7.8 hours available. Open QuotaBar to prepare a handoff.")
        XCTAssertEqual(result.alert?.kind, .continuity)
        XCTAssertEqual(result.memory.lastSuggestionID, s.id)
        XCTAssertEqual(result.memory.lastDeliveredAt, now)
    }

    func testIdenticalSuggestionDoesNotRepeat() {
        let s = suggestion()
        let memory = ContinuityAlertMemory(lastSuggestionID: s.id, lastDeliveredAt: now)
        let result = ContinuityNotificationPlanning.plan(
            suggestion: s, continuityEnabled: true,
            continuityAlertsEnabled: true, globalAlertsEnabled: true,
            memory: memory, now: now.addingTimeInterval(60))
        XCTAssertNil(result.alert)
    }

    func testNewSessionOrTargetFiresAgain() {
        let first = suggestion(session: "s1", target: .codex)
        let memory = ContinuityAlertMemory(lastSuggestionID: first.id, lastDeliveredAt: now)
        let secondSession = suggestion(session: "s2", target: .codex)
        let secondTarget = suggestion(session: "s1", target: .grok)
        XCTAssertNotNil(ContinuityNotificationPlanning.plan(
            suggestion: secondSession, continuityEnabled: true,
            continuityAlertsEnabled: true, globalAlertsEnabled: true,
            memory: memory, now: now).alert)
        XCTAssertNotNil(ContinuityNotificationPlanning.plan(
            suggestion: secondTarget, continuityEnabled: true,
            continuityAlertsEnabled: true, globalAlertsEnabled: true,
            memory: memory, now: now).alert)
    }

    func testDisabledFlagsSuppressAlerts() {
        let s = suggestion()
        for (c, ca, g) in [(false, true, true), (true, false, true), (true, true, false)] {
            let result = ContinuityNotificationPlanning.plan(
                suggestion: s, continuityEnabled: c,
                continuityAlertsEnabled: ca, globalAlertsEnabled: g,
                memory: ContinuityAlertMemory(), now: now)
            XCTAssertNil(result.alert, "c=\(c) ca=\(ca) g=\(g)")
        }
    }

    func testNoSuggestionReturnsNilWithoutUpdatingMemory() {
        let memory = ContinuityAlertMemory(lastSuggestionID: "x", lastDeliveredAt: now)
        let result = ContinuityNotificationPlanning.plan(
            suggestion: nil, continuityEnabled: true,
            continuityAlertsEnabled: true, globalAlertsEnabled: true,
            memory: memory, now: now.addingTimeInterval(10))
        XCTAssertNil(result.alert)
        XCTAssertEqual(result.memory, memory)
    }

    func testForecastBodyUsesAboutMinutes() {
        let s = suggestion(reason: .forecastRunningOut(emptyIn: 24 * 60, leadTime: nil))
        let body = ContinuityNotificationPlanning.body(for: s)
        XCTAssertEqual(
            body,
            "Claude may run out in about 24 minutes. Codex has about 7.8 hours available. Open QuotaBar to prepare a handoff.")
    }
}
