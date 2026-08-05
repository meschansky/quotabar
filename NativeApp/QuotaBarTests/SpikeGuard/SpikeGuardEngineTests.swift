import XCTest
@testable import QuotaBar

final class SpikeGuardEngineTests: XCTestCase {
    private let engine = SpikeGuardEngine()
    private let now = Date(timeIntervalSince1970: 3_000_000)
    private let baseline = SpikeBaseline(medianRate: 10, p90Rate: 12, observationCount: 20,
                                         activeDayCount: 5, phase: .middle)

    // MARK: - Step 1 (verbatim)

    func testOneAbnormalEvaluationOnlyStartsWatching() {
        let result = engine.evaluate(input: input(now: now, multiplier: 3.0),
                                     tracker: nil)
        XCTAssertEqual(result.assessment.phase, .watching)
        XCTAssertFalse(result.shouldNotify)
    }

    func testSameSpikeAfterFiveMinutesBecomesActiveOnce() {
        let first = engine.evaluate(input: input(now: now, multiplier: 3.0),
                                    tracker: nil)
        let second = engine.evaluate(
            input: input(now: now.addingTimeInterval(301), multiplier: 3.2),
            tracker: first.tracker)
        XCTAssertEqual(second.assessment.phase, .active)
        XCTAssertTrue(second.shouldNotify)

        let third = engine.evaluate(
            input: input(now: now.addingTimeInterval(360), multiplier: 3.1),
            tracker: second.tracker)
        XCTAssertFalse(third.shouldNotify)
    }

    func testTwoBelowRearmEvaluationsCloseTheEvent() {
        let result = driveActiveEvent()
        let firstLow = engine.evaluate(input: input(now: now.addingTimeInterval(700),
                                                    multiplier: 1.4),
                                       tracker: result.tracker)
        XCTAssertEqual(firstLow.assessment.phase, .cooldown)
        let secondLow = engine.evaluate(input: input(now: now.addingTimeInterval(760),
                                                     multiplier: 1.3),
                                        tracker: firstLow.tracker)
        XCTAssertEqual(secondLow.assessment.phase, .normal)
    }

    func testAnAnomalousReadingBetweenTwoBelowRearmReadingsKeepsTheEventOpen() {
        let active = driveActiveEvent()
        let firstLow = engine.evaluate(input: input(now: now.addingTimeInterval(700), multiplier: 1.4),
                                       tracker: active.tracker)
        XCTAssertEqual(firstLow.assessment.phase, .cooldown)

        let anomalousAgain = engine.evaluate(
            input: input(now: now.addingTimeInterval(760), multiplier: 3.0), tracker: firstLow.tracker)
        XCTAssertEqual(anomalousAgain.assessment.phase, .active)

        let secondLow = engine.evaluate(input: input(now: now.addingTimeInterval(820), multiplier: 1.4),
                                        tracker: anomalousAgain.tracker)
        XCTAssertEqual(secondLow.assessment.phase, .cooldown)
        XCTAssertNotNil(secondLow.tracker?.eventID)
    }

    /// A middle-zone reading (elevated, but neither anomalous nor below the
    /// rearm threshold) must break consecutivity exactly like an anomalous
    /// one — two below-rearm readings with only a middle-zone reading between
    /// them are not "two consecutive" and must not close the event.
    func testAMiddleZoneReadingBetweenTwoBelowRearmReadingsKeepsTheEventOpen() {
        let active = driveActiveEvent()
        let firstLow = engine.evaluate(input: input(now: now.addingTimeInterval(700), multiplier: 1.4),
                                       tracker: active.tracker)
        XCTAssertEqual(firstLow.assessment.phase, .cooldown)

        // rate = 2.0 * medianRate(10) = 20: below the anomaly threshold (25)
        // and above the rearm threshold (15) — neither anomalous nor below-rearm.
        let middleZone = engine.evaluate(
            input: input(now: now.addingTimeInterval(760), multiplier: 2.0), tracker: firstLow.tracker)
        XCTAssertNotEqual(middleZone.assessment.phase, .normal)

        let secondLow = engine.evaluate(input: input(now: now.addingTimeInterval(820), multiplier: 1.4),
                                        tracker: middleZone.tracker)
        XCTAssertEqual(secondLow.assessment.phase, .cooldown)
        XCTAssertNotNil(secondLow.tracker?.eventID)
    }

    // MARK: - Non-alertable inputs

    func testSubThreeePercentEventNeverBecomesAnomalous() {
        let result = engine.evaluate(input: input(now: now, multiplier: 5.0, consumedPercent: 2),
                                     tracker: nil)
        XCTAssertEqual(result.assessment.phase, .normal)
        XCTAssertFalse(result.shouldNotify)
        XCTAssertNil(result.tracker?.eventID)
    }

    func testMissingObservationReportsNormalWhenEvidenceIsHealthy() {
        let key = SpikeWindowKey(provider: .claude, label: "5h", resetsAt: now.addingTimeInterval(3600))
        let window = UsageWindow(label: "5h", usedPercent: 40, resetsAt: key.resetsAt, approximate: false)
        let noObservation = SpikeGuardEvaluationInput(
            key: key, window: window, baseline: baseline, observation: nil,
            evidenceSucceeded: true, evidenceIsFresh: true, sessionCount: 1, projectCount: 1,
            dominantCategory: nil, recommendation: nil, now: now)
        let result = engine.evaluate(input: noObservation, tracker: nil)
        XCTAssertEqual(result.assessment.phase, .normal)
        XCTAssertFalse(result.shouldNotify)
    }

    func testMissingBaselineReportsWarmingUp() {
        let key = SpikeWindowKey(provider: .claude, label: "5h", resetsAt: now.addingTimeInterval(3600))
        let window = UsageWindow(label: "5h", usedPercent: 40, resetsAt: key.resetsAt, approximate: false)
        let noBaseline = SpikeGuardEvaluationInput(
            key: key, window: window, baseline: nil, observation: nil,
            evidenceSucceeded: true, evidenceIsFresh: true, sessionCount: 1, projectCount: 1,
            dominantCategory: nil, recommendation: nil, now: now)
        let result = engine.evaluate(input: noBaseline, tracker: nil)
        XCTAssertEqual(result.assessment.phase, .warmingUp)
        XCTAssertFalse(result.shouldNotify)
    }

    func testUnsupportedProviderIsDisabled() {
        let result = engine.evaluate(input: input(now: now, multiplier: 5.0, provider: .grok),
                                     tracker: nil)
        XCTAssertEqual(result.assessment.phase, .disabled)
        XCTAssertFalse(result.shouldNotify)
        XCTAssertNil(result.tracker)
    }

    func testApproximateWindowIsDisabledEvenForClaude() {
        let result = engine.evaluate(input: input(now: now, multiplier: 5.0, approximate: true),
                                     tracker: nil)
        XCTAssertEqual(result.assessment.phase, .disabled)
        XCTAssertFalse(result.shouldNotify)
    }

    func testFailedEvidenceReportsUnavailable() {
        let result = engine.evaluate(input: input(now: now, multiplier: 5.0, evidenceSucceeded: false),
                                     tracker: nil)
        XCTAssertEqual(result.assessment.phase, .unavailable)
        XCTAssertFalse(result.shouldNotify)
    }

    func testStaleEvidenceCanStillReachWatchingButNeverNotifies() {
        let watching = engine.evaluate(
            input: input(now: now, multiplier: 3.0, evidenceIsFresh: false), tracker: nil)
        XCTAssertEqual(watching.assessment.phase, .watching)
        XCTAssertFalse(watching.shouldNotify)

        let stillStale = engine.evaluate(
            input: input(now: now.addingTimeInterval(301), multiplier: 3.2, evidenceIsFresh: false),
            tracker: watching.tracker)
        XCTAssertEqual(stillStale.assessment.phase, .active)
        XCTAssertFalse(stillStale.shouldNotify)
    }

    // MARK: - Watching that never sustains

    func testWatchingReturnsToNormalWhenTheNextReadingIsNotAnomalous() {
        let watching = engine.evaluate(input: input(now: now, multiplier: 3.0), tracker: nil)
        let result = engine.evaluate(input: input(now: now.addingTimeInterval(120), multiplier: 1.0),
                                     tracker: watching.tracker)
        XCTAssertEqual(result.assessment.phase, .normal)
        XCTAssertNil(result.tracker?.eventID)
    }

    // MARK: - Reset change / backward clock / non-finite

    func testChangedResetsAtClosesThePriorTrackerAndStartsFresh() {
        let first = engine.evaluate(input: input(now: now, multiplier: 3.0), tracker: nil)
        let newKeyInput = input(now: now.addingTimeInterval(301), multiplier: 3.2,
                                resetsAt: now.addingTimeInterval(9_999))
        let result = engine.evaluate(input: newKeyInput, tracker: first.tracker)
        // A different resetsAt means a different key, so the elapsed-sustain
        // clock restarts even though five minutes passed.
        XCTAssertEqual(result.assessment.phase, .watching)
        XCTAssertFalse(result.shouldNotify)
    }

    func testBackwardClockDiscardsTheEvaluation() {
        let watching = engine.evaluate(input: input(now: now, multiplier: 3.0), tracker: nil)
        let result = engine.evaluate(input: input(now: now.addingTimeInterval(-10), multiplier: 3.2),
                                     tracker: watching.tracker)
        XCTAssertEqual(result.assessment.phase, .watching)
        XCTAssertFalse(result.shouldNotify)
        XCTAssertEqual(result.tracker, watching.tracker)
    }

    func testNonFiniteRateDiscardsTheEvaluation() {
        let key = SpikeWindowKey(provider: .claude, label: "5h", resetsAt: now.addingTimeInterval(3600))
        let window = UsageWindow(label: "5h", usedPercent: 40, resetsAt: key.resetsAt, approximate: false)
        let observation = SpikeObservation(startedAt: now.addingTimeInterval(-600), endedAt: now,
                                           rate: .nan, consumedPercent: 6, sampleCount: 3)
        let badInput = SpikeGuardEvaluationInput(
            key: key, window: window, baseline: baseline, observation: observation,
            evidenceSucceeded: true, evidenceIsFresh: true, sessionCount: 1, projectCount: 1,
            dominantCategory: nil, recommendation: nil, now: now)
        let result = engine.evaluate(input: badInput, tracker: nil)
        XCTAssertEqual(result.assessment.phase, .normal)
        XCTAssertFalse(result.shouldNotify)
        XCTAssertNil(result.tracker)
    }

    // MARK: - User actions

    func testExpectedSuppressesTheActivationNotification() {
        let watching = engine.evaluate(input: input(now: now, multiplier: 3.0), tracker: nil)
        var expected = try! XCTUnwrap(watching.tracker)
        expected.action = .expected

        let active = engine.evaluate(input: input(now: now.addingTimeInterval(301), multiplier: 3.2),
                                     tracker: expected)
        XCTAssertEqual(active.assessment.phase, .active)
        XCTAssertFalse(active.shouldNotify)

        // Expected is scoped to this event only: it clears once the event closes.
        let firstLow = engine.evaluate(input: input(now: now.addingTimeInterval(700), multiplier: 1.4),
                                       tracker: active.tracker)
        let secondLow = engine.evaluate(input: input(now: now.addingTimeInterval(760), multiplier: 1.3),
                                        tracker: firstLow.tracker)
        XCTAssertEqual(secondLow.tracker?.action, SpikeGuardUserAction.none)
    }

    func testRemindFiresOnceAtRemindAtThenStopsFiring() {
        let first = engine.evaluate(input: input(now: now, multiplier: 3.0), tracker: nil)
        let active = engine.evaluate(input: input(now: now.addingTimeInterval(301), multiplier: 3.2),
                                     tracker: first.tracker)
        var reminded = try! XCTUnwrap(active.tracker)
        reminded.action = .remind
        reminded.remindAt = now.addingTimeInterval(900)

        let tooEarly = engine.evaluate(
            input: input(now: now.addingTimeInterval(400), multiplier: 3.1), tracker: reminded)
        XCTAssertFalse(tooEarly.shouldNotify)

        let atRemindTime = engine.evaluate(
            input: input(now: now.addingTimeInterval(900), multiplier: 3.1), tracker: tooEarly.tracker)
        XCTAssertTrue(atRemindTime.shouldNotify)
        XCTAssertNil(atRemindTime.tracker?.remindAt)

        let afterward = engine.evaluate(
            input: input(now: now.addingTimeInterval(950), multiplier: 3.1), tracker: atRemindTime.tracker)
        XCTAssertFalse(afterward.shouldNotify)
    }

    func testSilenceUntilResetPersistsAcrossAClosedAndReopenedEvent() {
        let watching = engine.evaluate(input: input(now: now, multiplier: 3.0), tracker: nil)
        var silenced = try! XCTUnwrap(watching.tracker)
        silenced.action = .silenceUntilReset

        let active = engine.evaluate(input: input(now: now.addingTimeInterval(301), multiplier: 3.2),
                                     tracker: silenced)
        XCTAssertFalse(active.shouldNotify)

        let firstLow = engine.evaluate(input: input(now: now.addingTimeInterval(700), multiplier: 1.4),
                                       tracker: active.tracker)
        let secondLow = engine.evaluate(input: input(now: now.addingTimeInterval(760), multiplier: 1.3),
                                        tracker: firstLow.tracker)
        XCTAssertEqual(secondLow.assessment.phase, .normal)
        XCTAssertEqual(secondLow.tracker?.action, .silenceUntilReset)

        // A brand new spike within the same key stays silenced too.
        let reopened = engine.evaluate(input: input(now: now.addingTimeInterval(1_100), multiplier: 3.0),
                                       tracker: secondLow.tracker)
        let reactive = engine.evaluate(
            input: input(now: now.addingTimeInterval(1_450), multiplier: 3.2), tracker: reopened.tracker)
        XCTAssertEqual(reactive.assessment.phase, .active)
        XCTAssertFalse(reactive.shouldNotify)
    }

    // MARK: - Recommendation

    func testNoSafeAlternativeWhenNothingElseQualifies() {
        let ranked = [
            RankedProvider(provider: .claude, capacityHours: 4, approximate: false, estimated: false),
            RankedProvider(provider: .codex, capacityHours: 3, approximate: false, estimated: false),
        ]
        let recommendation = SpikeGuardEngine.recommendation(
            spiking: .claude, ranked: ranked, sessionCount: 1, enabled: [.claude])
        XCTAssertNil(recommendation.alternative)
        XCTAssertFalse(recommendation.shouldReviewParallelWork)
    }

    func testApproximateAlternativesAreSkippedInFavourOfAMeasuredOne() {
        let ranked = [
            RankedProvider(provider: .claude, capacityHours: 4, approximate: false, estimated: false),
            RankedProvider(provider: .gemini, capacityHours: 9, approximate: true, estimated: false),
            RankedProvider(provider: .codex, capacityHours: 2, approximate: false, estimated: false),
        ]
        let recommendation = SpikeGuardEngine.recommendation(
            spiking: .claude, ranked: ranked, sessionCount: 2, enabled: [.claude, .gemini, .codex])
        XCTAssertEqual(recommendation.alternative?.provider, .codex)
        XCTAssertTrue(recommendation.shouldReviewParallelWork)
    }

    // MARK: - Helpers

    private func driveActiveEvent() -> SpikeGuardEvaluation {
        let first = engine.evaluate(input: input(now: now, multiplier: 3.0), tracker: nil)
        return engine.evaluate(input: input(now: now.addingTimeInterval(301), multiplier: 3.2),
                               tracker: first.tracker)
    }

    private func input(now: Date, multiplier: Double, consumedPercent: Double = 6,
                       evidenceSucceeded: Bool = true, evidenceIsFresh: Bool = true,
                       approximate: Bool = false, provider: ProviderID = .claude,
                       resetsAt: Date? = nil) -> SpikeGuardEvaluationInput {
        let effectiveResetsAt = resetsAt ?? self.now.addingTimeInterval(3600)
        let key = SpikeWindowKey(provider: provider, label: "5h", resetsAt: effectiveResetsAt)
        let window = UsageWindow(label: "5h", usedPercent: 40, resetsAt: effectiveResetsAt,
                                 approximate: approximate)
        let observation = SpikeObservation(startedAt: now.addingTimeInterval(-600), endedAt: now,
                                           rate: multiplier * baseline.medianRate,
                                           consumedPercent: consumedPercent, sampleCount: 3)
        return SpikeGuardEvaluationInput(
            key: key, window: window, baseline: baseline, observation: observation,
            evidenceSucceeded: evidenceSucceeded, evidenceIsFresh: evidenceIsFresh,
            sessionCount: 1, projectCount: 1, dominantCategory: nil, recommendation: nil, now: now)
    }
}
