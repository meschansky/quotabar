import XCTest
@testable import QuotaBar

/// Every user-facing string the Spike Guard card can show, and the two things
/// none of them may ever do: claim a project used a measurable share of the
/// quota, or carry a path.
final class SpikeGuardPresentationTests: XCTestCase {

    private let now = ISO8601.date(from: "2026-08-05T12:00:00Z")!

    private var key: SpikeWindowKey {
        SpikeWindowKey(provider: .claude, label: "5h",
                       resetsAt: now.addingTimeInterval(3_600))
    }

    private func recommendation(alternative: ProviderID? = .codex,
                                estimated: Bool = false,
                                parallel: Bool = true) -> SpikeGuardRecommendation {
        SpikeGuardRecommendation(
            alternative: alternative.map {
                RankedProvider(provider: $0, capacityHours: 4, approximate: false,
                               estimated: estimated)
            },
            shouldReviewParallelWork: parallel)
    }

    private func assessment(phase: SpikeGuardPhase = .active,
                           multiplier: Double? = 3.8, impact: Double? = 12,
                           span: TimeInterval? = 540, projected: Double? = 92,
                           sessionCount: Int = 3, projectCount: Int = 2,
                           category: ActivityCategory? = .buildEdit,
                           recommendation: SpikeGuardRecommendation? = nil,
                           provider: ProviderID = .claude)
        -> SpikeGuardAssessment {
        SpikeGuardAssessment(
            key: SpikeWindowKey(provider: provider, label: key.label,
                                resetsAt: key.resetsAt),
            phase: phase, observedRate: 80, baselineMedianRate: 12,
            baselineP90Rate: 14, multiplier: multiplier, consumedPercent: impact,
            observedSpan: span, projectedPercentIn30Minutes: projected,
            sessionCount: sessionCount, projectCount: projectCount,
            dominantCategory: category,
            recommendation: recommendation ?? self.recommendation())
    }

    private func contributor(_ name: String, sessions: Int = 2,
                            minutesAgo: Double = 1,
                            likelihood: SpikeContributor.Likelihood = .likelyMajor,
                            category: ActivityCategory = .buildEdit,
                            confidence: ActivityConfidence = .medium)
        -> SpikeContributor {
        SpikeContributor(id: name, projectName: name, sessionCount: sessions,
                         lastActivityAt: now.addingTimeInterval(-minutesAgo * 60),
                         category: category, confidence: confidence,
                         likelihood: likelihood)
    }

    private func make(assessment: SpikeGuardAssessment?,
                      contributors: [SpikeContributor] = [],
                      globalAlertsEnabled: Bool = true) -> SpikeGuardPresentation {
        SpikeGuardPresentation.make(assessment: assessment,
                                    contributors: contributors,
                                    globalAlertsEnabled: globalAlertsEnabled,
                                    now: now)
    }

    // MARK: - Active

    func testActivePresentationExplainsImpactAndRecommendation() throws {
        let value = make(assessment: assessment(),
                         contributors: [contributor("RepWiser")])

        XCTAssertEqual(value.state, .active)
        XCTAssertEqual(value.title, "Claude usage spike")
        XCTAssertEqual(value.eyebrow, "Current 5-hour window")
        XCTAssertTrue(value.summary.contains("12% in 9 minutes"), value.summary)
        XCTAssertTrue(value.summary.contains("3.8x your usual pace"), value.summary)
        XCTAssertEqual(value.impactText, "12% in 9 minutes")
        XCTAssertEqual(value.rateText, "3.8x your usual pace")
        XCTAssertEqual(value.projectionText, "On pace for 92% in 30 minutes")
        XCTAssertTrue(try XCTUnwrap(value.recommendation).contains("Codex"),
                      value.recommendation ?? "")
        XCTAssertFalse(value.accessibilityLabel.contains("/Users/"))
        XCTAssertTrue(value.accessibilityLabel.contains("Claude usage spike"))
        XCTAssertNil(value.alertsDisabledNotice)
    }

    func testProjectRowsNeverClaimExactQuota() {
        let value = make(assessment: assessment(),
                         contributors: [contributor("RepWiser"),
                                        contributor("SchemaStruct", sessions: 1,
                                                    likelihood: .possible)])

        XCTAssertEqual(value.projects.map(\.name), ["RepWiser", "SchemaStruct"])
        XCTAssertEqual(value.projects.map(\.sessionText),
                       ["2 sessions", "1 session"])
        XCTAssertTrue(value.projects.allSatisfy {
            !$0.detail.contains("%")
                && ($0.detail.contains("likely") || $0.detail.contains("possible"))
        }, value.projects.map(\.detail).joined(separator: " | "))
        XCTAssertTrue(value.projects[0].detail.contains("likely major contributor"))
        XCTAssertTrue(value.projects[1].detail.contains("possible contributor"))
    }

    /// The card names projects; its accessibility label counts them. Reading a
    /// list aloud is the user's choice, not something a summary does for them.
    func testTheAccessibilityLabelCountsProjectsWithoutNamingThem() throws {
        let value = make(assessment: assessment(),
                         contributors: [contributor("RepWiser"),
                                        contributor("SchemaStruct")])

        XCTAssertFalse(value.accessibilityLabel.contains("RepWiser"))
        XCTAssertTrue(value.accessibilityLabel.contains("2 local projects"),
                      value.accessibilityLabel)
    }

    func testAnEstimatedAlternativeDisclosesTheInference() throws {
        let value = make(assessment: assessment(
            recommendation: recommendation(estimated: true)))
        let text = try XCTUnwrap(value.recommendation)
        XCTAssertTrue(text.contains("est."), text)
    }

    func testNoAlternativeStillAdvisesOnParallelWork() throws {
        let value = make(assessment: assessment(
            recommendation: recommendation(alternative: nil, parallel: true)))
        let text = try XCTUnwrap(value.recommendation)
        XCTAssertFalse(text.contains("Codex"))
        XCTAssertTrue(text.localizedCaseInsensitiveContains("more than one"), text)
    }

    func testASingleSessionIsNotAskedToPauseAnything() {
        let value = make(assessment: assessment(
            sessionCount: 1,
            recommendation: recommendation(alternative: nil, parallel: false)))
        XCTAssertNil(value.recommendation)
    }

    func testAlertsOffIsStatedOnTheCardBecauseNothingWillBeSpoken() throws {
        let value = make(assessment: assessment(), globalAlertsEnabled: false)
        let notice = try XCTUnwrap(value.alertsDisabledNotice)
        XCTAssertTrue(notice.localizedCaseInsensitiveContains("alerts are off"),
                      notice)
    }

    // MARK: - Every other state

    func testNoAssessmentAndOrdinaryBurnShowNoCard() {
        XCTAssertEqual(make(assessment: nil).state, .hidden)
        XCTAssertEqual(make(assessment: assessment(phase: .normal)).state, .hidden)
        XCTAssertEqual(make(assessment: assessment(phase: .disabled)).state, .hidden)
    }

    func testWarmingWatchingCooldownAndUnavailableAreCalmAndSpecific() {
        let warming = make(assessment: assessment(phase: .warmingUp))
        XCTAssertEqual(warming.state, .warmingUp)
        XCTAssertTrue(warming.summary.localizedCaseInsensitiveContains("your own"),
                      warming.summary)

        let watching = make(assessment: assessment(phase: .watching))
        XCTAssertEqual(watching.state, .watching)
        XCTAssertEqual(watching.title, "Watching Claude's burn rate")

        let cooldown = make(assessment: assessment(phase: .cooldown))
        XCTAssertEqual(cooldown.state, .cooldown)
        XCTAssertEqual(cooldown.title, "Claude spike is easing")

        let unavailable = make(assessment: assessment(phase: .unavailable))
        XCTAssertEqual(unavailable.state, .unavailable)
        XCTAssertNil(unavailable.impactText,
                     "an unjudged window has no numbers to show")
        XCTAssertNil(unavailable.recommendation)
    }

    /// A hidden or unjudged card still has to answer every accessor without a
    /// number appearing out of nowhere.
    func testEveryStateHasATitleASummaryAndAnAccessibilityLabel() {
        for phase in SpikeGuardPhase.allCases {
            let value = make(assessment: assessment(phase: phase))
            XCTAssertFalse(value.title.isEmpty, phase.rawValue)
            XCTAssertFalse(value.summary.isEmpty, phase.rawValue)
            XCTAssertFalse(value.accessibilityLabel.isEmpty, phase.rawValue)
            XCTAssertFalse(value.accessibilityLabel.contains("/Users/"),
                           phase.rawValue)
        }
    }

    /// Contributors are only worth naming while something is happening, and the
    /// coordinator already refuses to publish them otherwise — but the card is
    /// the surface that would show them, so it refuses too.
    func testProjectsAreDroppedWhenThereIsNoLiveEvent() {
        for phase in [SpikeGuardPhase.normal, .warmingUp, .unavailable, .disabled] {
            let value = make(assessment: assessment(phase: phase),
                             contributors: [contributor("RepWiser")])
            XCTAssertTrue(value.projects.isEmpty, phase.rawValue)
        }
    }

    func testAnUnmeasuredNumberIsOmittedRatherThanShownAsZero() {
        let value = make(assessment: assessment(multiplier: nil, impact: nil,
                                                span: nil, projected: nil))
        XCTAssertNil(value.impactText)
        XCTAssertNil(value.rateText)
        XCTAssertNil(value.projectionText)
        XCTAssertFalse(value.summary.contains("0%"), value.summary)
    }

    func testCodexSpikesSayCodex() {
        let value = make(assessment: assessment(provider: .codex))
        XCTAssertEqual(value.title, "Codex usage spike")
    }

    /// The copy action's text is the presentation's, so the clipboard and the
    /// card can never disagree — and it names no project.
    func testCopyGuidanceIsAggregateOnly() throws {
        let value = make(assessment: assessment(),
                         contributors: [contributor("RepWiser")])
        let text = try XCTUnwrap(value.copyGuidanceText)
        XCTAssertEqual(text, "Pause new Claude work and continue in Codex; "
                           + "QuotaBar shows safer capacity there.")
        XCTAssertFalse(text.contains("RepWiser"))

        let none = make(assessment: assessment(
            recommendation: recommendation(alternative: nil)))
        XCTAssertNil(none.copyGuidanceText, "nothing to copy without a target")
    }
}
