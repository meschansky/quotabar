import XCTest
@testable import QuotaBar

/// The one place a spike becomes text macOS will show on a lock screen, in
/// Notification Centre, and on a screen share. Every assertion here is about
/// what that text may say — aggregates only — and about how few of them there
/// are.
final class SpikeGuardNotificationPlanningTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_715_200)
    private let eventID = UUID()

    private var key: SpikeWindowKey {
        SpikeWindowKey(provider: .claude, label: "5h",
                       resetsAt: now.addingTimeInterval(3_600))
    }

    private func assessment(phase: SpikeGuardPhase = .active,
                           sessionCount: Int = 3, projectCount: Int = 2,
                           consumed: Double? = 12, span: TimeInterval? = 600,
                           multiplier: Double? = 6,
                           category: ActivityCategory? = .buildEdit)
        -> SpikeGuardAssessment {
        SpikeGuardAssessment(
            key: key, phase: phase, observedRate: 72, baselineMedianRate: 12,
            baselineP90Rate: 12, multiplier: multiplier, consumedPercent: consumed,
            observedSpan: span, projectedPercentIn30Minutes: 98,
            sessionCount: sessionCount, projectCount: projectCount,
            dominantCategory: category,
            recommendation: SpikeGuardRecommendation(
                alternative: RankedProvider(provider: .codex, capacityHours: 4,
                                            approximate: false, estimated: false),
                shouldReviewParallelWork: true))
    }

    private func request(isReminder: Bool = false) -> SpikeAlertRequest {
        SpikeAlertRequest(eventID: eventID, isReminder: isReminder)
    }

    private func plan(assessment: SpikeGuardAssessment?,
                      request: SpikeAlertRequest?,
                      globalAlertsEnabled: Bool = true,
                      providerAlertsEnabled: Bool = true,
                      spikeGuardEnabled: Bool = true)
        -> NotificationPlanning.Alert? {
        SpikeGuardNotificationPlanning.plan(
            assessment: assessment, request: request,
            globalAlertsEnabled: globalAlertsEnabled,
            providerAlertsEnabled: providerAlertsEnabled,
            spikeGuardEnabled: spikeGuardEnabled)
    }

    // MARK: - Wording

    func testActiveSpikeNotificationContainsNoProjectOrCategory() throws {
        let alert = try XCTUnwrap(plan(assessment: assessment(), request: request()))

        XCTAssertEqual(alert.kind, .spike)
        XCTAssertEqual(alert.id, "spike:\(eventID.uuidString)")
        XCTAssertEqual(alert.title, "Claude usage spike")
        XCTAssertEqual(alert.body,
                       "12% used in 10 minutes — 6x your normal pace. "
                           + "3 local sessions may be contributing. "
                           + "Open QuotaBar to inspect.")
        for forbidden in ["RepWiser", "/Users/", "Build & edit", "session-123",
                          "project", "Project"] {
            XCTAssertFalse(alert.body.contains(forbidden), forbidden)
            XCTAssertFalse(alert.title.contains(forbidden), forbidden)
        }
    }

    func testOneSessionIsSingularAndNoSessionsIsNotMentioned() throws {
        let single = try XCTUnwrap(plan(assessment: assessment(sessionCount: 1),
                                        request: request()))
        XCTAssertTrue(single.body.contains("1 local session may be contributing."),
                      single.body)

        let none = try XCTUnwrap(plan(assessment: assessment(sessionCount: 0),
                                      request: request()))
        XCTAssertFalse(none.body.contains("session"), none.body)
        XCTAssertEqual(none.body,
                       "12% used in 10 minutes — 6x your normal pace. "
                           + "Open QuotaBar to inspect.")
    }

    /// A whole multiplier reads as "6x", a fractional one keeps one decimal,
    /// and the percentage is rounded the way every other number in the app is.
    func testAFractionalMultiplierKeepsOneDecimalAndPercentsAreRounded() throws {
        let alert = try XCTUnwrap(plan(
            assessment: assessment(consumed: 12.5, multiplier: 3.4),
            request: request()))
        XCTAssertTrue(alert.body.hasPrefix("12% used in 10 minutes — 3.4x your normal pace."),
                      alert.body)
    }

    /// The engine cannot reach a live event without a baseline and an
    /// in-progress observation, so a missing number here means something is
    /// wrong — and an alert with a number invented for it would be worse than
    /// no alert at all.
    func testAnUnmeasuredSpikeSaysNothing() {
        XCTAssertNil(plan(assessment: assessment(consumed: nil), request: request()))
        XCTAssertNil(plan(assessment: assessment(span: nil), request: request()))
        XCTAssertNil(plan(assessment: assessment(multiplier: nil), request: request()))
    }

    func testAReminderIsItsOwnNotificationNotAReplacement() throws {
        let alert = try XCTUnwrap(plan(assessment: assessment(),
                                       request: request(isReminder: true)))
        XCTAssertEqual(alert.id, "spike:\(eventID.uuidString):reminder")
        XCTAssertEqual(alert.title, "Claude is still spiking")
    }

    func testCodexSpikeNamesCodex() throws {
        let codex = SpikeGuardAssessment(
            key: SpikeWindowKey(provider: .codex, label: "5h", resetsAt: nil),
            phase: .active, observedRate: 72, baselineMedianRate: 12,
            baselineP90Rate: 12, multiplier: 6, consumedPercent: 12,
            observedSpan: 600, projectedPercentIn30Minutes: 98, sessionCount: 1,
            projectCount: 1, dominantCategory: nil, recommendation: nil)

        let alert = try XCTUnwrap(plan(assessment: codex, request: request()))
        XCTAssertEqual(alert.title, "Codex usage spike")
    }

    // MARK: - Gates

    func testNoRequestIsNoAlert() {
        XCTAssertNil(plan(assessment: assessment(), request: nil))
    }

    func testGlobalAlertsOffSilencesEverything() {
        XCTAssertNil(plan(assessment: assessment(), request: request(),
                          globalAlertsEnabled: false))
    }

    func testProviderAlertsOffSilencesThatProvider() {
        XCTAssertNil(plan(assessment: assessment(), request: request(),
                          providerAlertsEnabled: false))
    }

    /// The consent can be withdrawn between the refresh that asked and the
    /// delivery that would have spoken.
    func testFeatureOffSilencesAnAlertAlreadyAskedFor() {
        XCTAssertNil(plan(assessment: assessment(), request: request(),
                          spikeGuardEnabled: false))
    }

    func testAMissingAssessmentIsNoAlert() {
        XCTAssertNil(plan(assessment: nil, request: request()))
    }

    /// The engine only asks while an event is active — a cooling one has
    /// already fallen back — and the planner refuses every other phase rather
    /// than trusting that.
    func testOnlyAnActiveEventIsWorthSaying() {
        for phase in [SpikeGuardPhase.disabled, .warmingUp, .normal, .watching,
                      .cooldown, .unavailable] {
            XCTAssertNil(plan(assessment: assessment(phase: phase),
                              request: request()), phase.rawValue)
        }
        XCTAssertNotNil(plan(assessment: assessment(phase: .active),
                             request: request()))
    }

    /// The whole point of the impact floor: a spike that has consumed almost
    /// nothing is not worth interrupting anyone for.
    func testATrivialImpactIsNotWorthAnAlert() {
        XCTAssertNil(plan(assessment: assessment(consumed: 1), request: request()))
    }
}
