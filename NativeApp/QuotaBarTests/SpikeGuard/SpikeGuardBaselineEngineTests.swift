import XCTest
@testable import QuotaBar

final class SpikeGuardBaselineEngineTests: XCTestCase {
    private let engine = SpikeGuardBaselineEngine()
    private let now = Date(timeIntervalSince1970: 2_000_000)
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    // MARK: - resetPhase

    func testFiveHourWindowUsesEarlyMiddleAndLateResetPhases() {
        XCTAssertEqual(engine.resetPhase(label: "5h",
                                         resetsAt: now.addingTimeInterval(4 * 3600),
                                         at: now), .early)
        XCTAssertEqual(engine.resetPhase(label: "5h",
                                         resetsAt: now.addingTimeInterval(2 * 3600),
                                         at: now), .middle)
        XCTAssertEqual(engine.resetPhase(label: "5h",
                                         resetsAt: now.addingTimeInterval(30 * 60),
                                         at: now), .late)
    }

    func testWeekAndOpusLabelsUseSevenDayNominalDuration() {
        XCTAssertEqual(engine.resetPhase(label: "week",
                                         resetsAt: now.addingTimeInterval(6 * 86_400),
                                         at: now), .early)
        XCTAssertEqual(engine.resetPhase(label: "opus",
                                         resetsAt: now.addingTimeInterval(3 * 86_400),
                                         at: now), .middle)
        XCTAssertEqual(engine.resetPhase(label: "week",
                                         resetsAt: now.addingTimeInterval(12 * 3600),
                                         at: now), .late)
    }

    func testUnknownLabelUsesDefaultLookbackDuration() {
        XCTAssertEqual(engine.resetPhase(label: "~day",
                                         resetsAt: now.addingTimeInterval(5 * 3600),
                                         at: now), .early)
        XCTAssertEqual(engine.resetPhase(label: "~day",
                                         resetsAt: now.addingTimeInterval(3 * 3600),
                                         at: now), .middle)
        XCTAssertEqual(engine.resetPhase(label: "~day",
                                         resetsAt: now.addingTimeInterval(1 * 3600),
                                         at: now), .late)
    }

    func testResetPhaseClampsPastResetToLate() {
        XCTAssertEqual(engine.resetPhase(label: "5h",
                                         resetsAt: now.addingTimeInterval(-3600),
                                         at: now), .late)
    }

    // MARK: - baseline eligibility

    func testBaselineRequiresEightRatesAcrossTwoLocalDays() {
        let oneDay = samples(dayOffsets: [0], ratesPerDay: 8)
        XCTAssertNil(engine.baseline(samples: oneDay, provider: .claude,
                                     label: "5h", phase: .middle,
                                     excludingAfter: now, calendar: utc))

        let twoDays = samples(dayOffsets: [-1, 0], ratesPerDay: 4)
        let value = engine.baseline(samples: twoDays, provider: .claude,
                                    label: "5h", phase: .middle,
                                    excludingAfter: now, calendar: utc)
        XCTAssertEqual(value?.observationCount, 8)
        XCTAssertEqual(value?.activeDayCount, 2)
    }

    func testBaselineIgnoresSamplesFromDifferentProvider() {
        let codexSamples = samples(dayOffsets: [-1, 0], ratesPerDay: 4, provider: .codex)
        let value = engine.baseline(samples: codexSamples, provider: .claude,
                                    label: "5h", phase: .middle,
                                    excludingAfter: now, calendar: utc)
        XCTAssertNil(value)
    }

    func testBaselineIgnoresSamplesFromDifferentLabel() {
        let weekSamples = samples(dayOffsets: [-1, 0], ratesPerDay: 4, label: "week")
        let value = engine.baseline(samples: weekSamples, provider: .claude,
                                    label: "5h", phase: .middle,
                                    excludingAfter: now, calendar: utc)
        XCTAssertNil(value)
    }

    func testBaselineExcludesObservationEndingAtOrAfterCutoff() {
        var allSamples = samples(dayOffsets: [-2, -1], ratesPerDay: 4)
        let reset = now.addingTimeInterval(2.5 * 3600)
        allSamples.append(contentsOf: [
            ActivitySample(timestamp: now.addingTimeInterval(-120), provider: .claude,
                           label: "5h", usedPercent: 50, resetsAt: reset),
            ActivitySample(timestamp: now, provider: .claude, label: "5h",
                           usedPercent: 55, resetsAt: reset),
        ])
        let value = engine.baseline(samples: allSamples, provider: .claude,
                                    label: "5h", phase: .middle,
                                    excludingAfter: now, calendar: utc)
        XCTAssertEqual(value?.observationCount, 8)
    }

    func testBaselineAcceptsIntervalsAtInclusiveBounds() {
        var allSamples = samples(dayOffsets: [-2, -1], ratesPerDay: 3)
        allSamples.append(contentsOf: pair(startOffset: -3 * 86_400, gap: 60, delta: 2))
        allSamples.append(contentsOf: pair(startOffset: -3 * 86_400 + 200, gap: 1800, delta: 2))
        let value = engine.baseline(samples: allSamples, provider: .claude,
                                    label: "5h", phase: .middle,
                                    excludingAfter: now, calendar: utc)
        XCTAssertEqual(value?.observationCount, 8)
    }

    func testBaselineRejectsIntervalsOutsideOneToThirtyMinuteBounds() {
        var allSamples = samples(dayOffsets: [-2, -1], ratesPerDay: 4)
        allSamples.append(contentsOf: pair(startOffset: -3 * 86_400, gap: 59, delta: 2))
        allSamples.append(contentsOf: pair(startOffset: -3 * 86_400 + 100, gap: 1801, delta: 2))
        let value = engine.baseline(samples: allSamples, provider: .claude,
                                    label: "5h", phase: .middle,
                                    excludingAfter: now, calendar: utc)
        XCTAssertEqual(value?.observationCount, 8)
    }

    func testResetSizedDropProducesNoRateObservation() {
        var allSamples = samples(dayOffsets: [-2, -1], ratesPerDay: 4)
        allSamples.append(contentsOf: pair(startOffset: -3 * 86_400, gap: 300, delta: -10))
        let value = engine.baseline(samples: allSamples, provider: .claude,
                                    label: "5h", phase: .middle,
                                    excludingAfter: now, calendar: utc)
        XCTAssertEqual(value?.observationCount, 8)
    }

    func testBaselineRejectsSmallNegativeDelta() {
        var allSamples = samples(dayOffsets: [-2, -1], ratesPerDay: 4)
        allSamples.append(contentsOf: pair(startOffset: -3 * 86_400, gap: 300, delta: -1))
        let value = engine.baseline(samples: allSamples, provider: .claude,
                                    label: "5h", phase: .middle,
                                    excludingAfter: now, calendar: utc)
        XCTAssertEqual(value?.observationCount, 8)
    }

    func testBaselineRejectsResetTimestampAdvanceBeyondTolerance() {
        var allSamples = samples(dayOffsets: [-2, -1], ratesPerDay: 4)
        allSamples.append(contentsOf: pair(startOffset: -3 * 86_400, gap: 300, delta: 2,
                                           resetAdvanceBy: 300))
        let value = engine.baseline(samples: allSamples, provider: .claude,
                                    label: "5h", phase: .middle,
                                    excludingAfter: now, calendar: utc)
        XCTAssertEqual(value?.observationCount, 8)
    }

    func testBaselineRejectsPairWhereOnlyOneSideHasAResetTime() {
        var allSamples = samples(dayOffsets: [-2, -1], ratesPerDay: 4)
        let start = now.addingTimeInterval(-3 * 86_400)
        let end = start.addingTimeInterval(300)
        allSamples.append(contentsOf: [
            ActivitySample(timestamp: start, provider: .claude, label: "5h",
                           usedPercent: 10, resetsAt: nil),
            ActivitySample(timestamp: end, provider: .claude, label: "5h",
                           usedPercent: 12, resetsAt: end.addingTimeInterval(2.5 * 3600)),
        ])
        let value = engine.baseline(samples: allSamples, provider: .claude,
                                    label: "5h", phase: .middle,
                                    excludingAfter: now, calendar: utc)
        XCTAssertEqual(value?.observationCount, 8)
    }

    // MARK: - sameResetIdentity

    func testSameResetIdentityAcceptsBothNil() {
        XCTAssertTrue(SpikeGuardBaselineEngine.sameResetIdentity(nil, nil))
    }

    func testSameResetIdentityRejectsExactlyOneNil() {
        XCTAssertFalse(SpikeGuardBaselineEngine.sameResetIdentity(nil, now))
        XCTAssertFalse(SpikeGuardBaselineEngine.sameResetIdentity(now, nil))
    }

    func testSameResetIdentityRejectsDatesBeyondResetAdvanceTolerance() {
        XCTAssertTrue(SpikeGuardBaselineEngine.sameResetIdentity(
            now, now.addingTimeInterval(ForecastEngine.resetAdvance)))
        XCTAssertFalse(SpikeGuardBaselineEngine.sameResetIdentity(
            now, now.addingTimeInterval(ForecastEngine.resetAdvance + 1)))
    }

    func testBaselineRejectsZeroDelta() {
        var allSamples = samples(dayOffsets: [-2, -1], ratesPerDay: 4)
        allSamples.append(contentsOf: pair(startOffset: -3 * 86_400, gap: 300, delta: 0))
        let value = engine.baseline(samples: allSamples, provider: .claude,
                                    label: "5h", phase: .middle,
                                    excludingAfter: now, calendar: utc)
        XCTAssertEqual(value?.observationCount, 8)
    }

    func testBaselineRejectsDuplicateTimestamps() {
        var allSamples = samples(dayOffsets: [-2, -1], ratesPerDay: 4)
        allSamples.append(contentsOf: pair(startOffset: -3 * 86_400, gap: 0, delta: 2))
        let value = engine.baseline(samples: allSamples, provider: .claude,
                                    label: "5h", phase: .middle,
                                    excludingAfter: now, calendar: utc)
        XCTAssertEqual(value?.observationCount, 8)
    }

    func testBaselineSortsSamplesRegardlessOfInputOrderBackwardClocks() {
        let ordered = samples(dayOffsets: [-1, 0], ratesPerDay: 4)
        let shuffled = Array(ordered.reversed())
        let orderedValue = engine.baseline(samples: ordered, provider: .claude,
                                           label: "5h", phase: .middle,
                                           excludingAfter: now, calendar: utc)
        let shuffledValue = engine.baseline(samples: shuffled, provider: .claude,
                                            label: "5h", phase: .middle,
                                            excludingAfter: now, calendar: utc)
        XCTAssertEqual(orderedValue, shuffledValue)
    }

    func testBaselineRejectsNaNAndInfiniteUsedPercent() {
        var allSamples = samples(dayOffsets: [-2, -1], ratesPerDay: 4)
        allSamples.append(contentsOf: pair(startOffset: -3 * 86_400, gap: 300, delta: .nan))
        allSamples.append(contentsOf: pair(startOffset: -3 * 86_400 + 1_000, gap: 300,
                                           delta: .infinity))
        let value = engine.baseline(samples: allSamples, provider: .claude,
                                    label: "5h", phase: .middle,
                                    excludingAfter: now, calendar: utc)
        XCTAssertEqual(value?.observationCount, 8)
    }

    func testBaselineExcludesObservationsOutsideRequestedPhase() {
        let earlyPhaseSamples = samples(dayOffsets: [-2, -1], ratesPerDay: 4,
                                        resetGap: 4.9 * 3600)
        let middleValue = engine.baseline(samples: earlyPhaseSamples, provider: .claude,
                                          label: "5h", phase: .middle,
                                          excludingAfter: now, calendar: utc)
        let earlyValue = engine.baseline(samples: earlyPhaseSamples, provider: .claude,
                                         label: "5h", phase: .early,
                                         excludingAfter: now, calendar: utc)
        XCTAssertNil(middleValue)
        XCTAssertEqual(earlyValue?.observationCount, 8)
    }

    func testBaselineUsesMedianAndP90FromStatisticsHelpers() throws {
        var allSamples: [ActivitySample] = []
        let deltasByDay: [[Double]] = [[1, 2, 3, 4], [5, 6, 7, 8]]
        for (dayIndex, dayOffset) in [-2, -1].enumerated() {
            for (index, delta) in deltasByDay[dayIndex].enumerated() {
                allSamples.append(contentsOf: pair(
                    startOffset: TimeInterval(dayOffset) * 86_400 + Double(index) * 5_000,
                    gap: 600, delta: delta))
            }
        }
        let value = try XCTUnwrap(engine.baseline(samples: allSamples, provider: .claude,
                                                   label: "5h", phase: .middle,
                                                   excludingAfter: now, calendar: utc))
        let rates = (1...8).map { Double($0) * 6.0 }
        XCTAssertEqual(value.medianRate, try XCTUnwrap(Statistics.median(rates)), accuracy: 0.0001)
        XCTAssertEqual(value.p90Rate, try XCTUnwrap(Statistics.percentile(rates, p: 90)),
                       accuracy: 0.0001)
        XCTAssertEqual(value.observationCount, 8)
        XCTAssertEqual(value.activeDayCount, 2)
    }

    // MARK: - currentObservation

    func testCurrentObservationRequiresAtLeastThreeSamples() {
        let reset = now.addingTimeInterval(3600)
        let key = SpikeWindowKey(provider: .claude, label: "5h", resetsAt: reset)
        let twoSamples = [
            currentSample(offset: -600, used: 10, resetsAt: reset),
            currentSample(offset: -300, used: 15, resetsAt: reset),
        ]
        XCTAssertNil(engine.currentObservation(samples: twoSamples, key: key, now: now))
    }

    func testCurrentObservationRequiresSpanWithinFiveToThirtyMinutes() {
        let reset = now.addingTimeInterval(3600)
        let key = SpikeWindowKey(provider: .claude, label: "5h", resetsAt: reset)
        let tooShort = [
            currentSample(offset: -120, used: 10, resetsAt: reset),
            currentSample(offset: -60, used: 13, resetsAt: reset),
            currentSample(offset: 0, used: 16, resetsAt: reset),
        ]
        XCTAssertNil(engine.currentObservation(samples: tooShort, key: key, now: now))

        let tooLong = [
            currentSample(offset: -2_400, used: 10, resetsAt: reset),
            currentSample(offset: -1_200, used: 13, resetsAt: reset),
            currentSample(offset: 0, used: 16, resetsAt: reset),
        ]
        XCTAssertNil(engine.currentObservation(samples: tooLong, key: key, now: now))
    }

    func testCurrentObservationRequiresAtLeastThreePercentDelta() {
        let reset = now.addingTimeInterval(3600)
        let key = SpikeWindowKey(provider: .claude, label: "5h", resetsAt: reset)
        let smallDelta = [
            currentSample(offset: -600, used: 10, resetsAt: reset),
            currentSample(offset: -300, used: 11, resetsAt: reset),
            currentSample(offset: 0, used: 12, resetsAt: reset),
        ]
        XCTAssertNil(engine.currentObservation(samples: smallDelta, key: key, now: now))
    }

    func testCurrentObservationRejectsNonFiniteDelta() {
        let reset = now.addingTimeInterval(3600)
        let key = SpikeWindowKey(provider: .claude, label: "5h", resetsAt: reset)
        let invalid = [
            currentSample(offset: -600, used: 10, resetsAt: reset),
            currentSample(offset: -300, used: 15, resetsAt: reset),
            currentSample(offset: 0, used: .infinity, resetsAt: reset),
        ]
        XCTAssertNil(engine.currentObservation(samples: invalid, key: key, now: now))
    }

    func testCurrentObservationReturnsObservationForValidSpike() throws {
        let reset = now.addingTimeInterval(3600)
        let key = SpikeWindowKey(provider: .claude, label: "5h", resetsAt: reset)
        let samples = [
            currentSample(offset: -600, used: 10, resetsAt: reset),
            currentSample(offset: -300, used: 15, resetsAt: reset),
            currentSample(offset: 0, used: 20, resetsAt: reset),
        ]
        let observation = try XCTUnwrap(engine.currentObservation(samples: samples, key: key, now: now))
        XCTAssertEqual(observation.startedAt, now.addingTimeInterval(-600))
        XCTAssertEqual(observation.endedAt, now)
        XCTAssertEqual(observation.consumedPercent, 10, accuracy: 0.0001)
        XCTAssertEqual(observation.sampleCount, 3)
        XCTAssertEqual(observation.rate, 10 / (600.0 / 3600.0), accuracy: 0.0001)
    }

    func testCurrentObservationIgnoresSamplesForDifferentWindow() {
        let reset = now.addingTimeInterval(3600)
        let otherReset = now.addingTimeInterval(7200)
        let key = SpikeWindowKey(provider: .claude, label: "5h", resetsAt: reset)
        let samples = [
            currentSample(offset: -600, used: 10, resetsAt: otherReset),
            currentSample(offset: -300, used: 15, resetsAt: otherReset),
            currentSample(offset: 0, used: 20, resetsAt: otherReset),
            currentSample(offset: -600, used: 10, provider: .codex, resetsAt: reset),
        ]
        XCTAssertNil(engine.currentObservation(samples: samples, key: key, now: now))
    }

    /// A reset time that has been through storage is not comparable to the
    /// live one by value: `HistoryStore` keeps it as a Double epoch, and
    /// `Date`'s conversion between its own reference date and the epoch is not
    /// bit-exact in that direction. Roughly half of all real reset times come
    /// back a fraction of a microsecond off — the same instant, a different
    /// value — and on the user's own database 1418 of 1588 Claude samples carry
    /// exactly such a fractional reset. Matching exactly left most real windows
    /// permanently unmeasured, visible only as a missing rate and never as an
    /// error.
    func testCurrentObservationMeasuresAWindowWhoseResetTimeDidNotSurviveStorage()
        throws {
        let live = Self.instantThatDoesNotSurviveStorage
        let reset = live.addingTimeInterval(3_600)
        let stored = Date(timeIntervalSince1970: reset.timeIntervalSince1970)
        XCTAssertNotEqual(stored, reset,
                          "this fixture must be one of the reset times that does not round-trip")
        XCTAssertEqual(stored.timeIntervalSince(reset), 0, accuracy: 0.001,
                       "and it must still be the same instant, not a different window")

        let key = SpikeWindowKey(provider: .claude, label: "5h", resetsAt: reset)
        let samples = [
            ActivitySample(timestamp: live.addingTimeInterval(-600), provider: .claude,
                           label: "5h", usedPercent: 10, resetsAt: stored),
            ActivitySample(timestamp: live.addingTimeInterval(-300), provider: .claude,
                           label: "5h", usedPercent: 15, resetsAt: stored),
            ActivitySample(timestamp: live, provider: .claude, label: "5h",
                           usedPercent: 20, resetsAt: stored),
        ]

        let observation = try XCTUnwrap(
            engine.currentObservation(samples: samples, key: key, now: live))
        XCTAssertEqual(observation.sampleCount, 3)
        XCTAssertEqual(observation.consumedPercent, 10, accuracy: 0.0001)
    }

    // MARK: - Helpers

    /// An instant whose reset time one hour later does not come back from a
    /// `timeIntervalSince1970` round trip as an equal value. Searched for
    /// rather than hard-coded, so the constant cannot be "tidied" back into
    /// the lucky half without the search failing loudly.
    ///
    /// Anchored in 2026 on purpose: the loss is a rounding artefact of the
    /// 978,307,200-second offset between `Date`'s reference date and the Unix
    /// epoch, so it only appears at present-day magnitudes. This suite's own
    /// `now` of 2,000,000 is far too small to show it.
    private static let instantThatDoesNotSurviveStorage: Date = {
        let base = Date(timeIntervalSince1970: 1_785_715_200).timeIntervalSinceReferenceDate
        for step in 1...1_000 {
            let candidate = Date(timeIntervalSinceReferenceDate: base + Double(step) * 1e-7)
            let reset = candidate.addingTimeInterval(3_600)
            if Date(timeIntervalSince1970: reset.timeIntervalSince1970) != reset {
                return candidate
            }
        }
        return Date(timeIntervalSinceReferenceDate: base)
    }()

    /// A chain of samples one to thirty minutes apart, all sharing one reset
    /// identity per day, spread across the given day offsets from `now`.
    /// `ratesPerDay` adjacent pairs are produced per day (so `ratesPerDay + 1`
    /// samples), each ending well before `now` so the default cutoff never
    /// excludes them.
    private func samples(dayOffsets: [Int], ratesPerDay: Int,
                         provider: ProviderID = .claude, label: String = "5h",
                         resetGap: TimeInterval = 2.5 * 3600) -> [ActivitySample] {
        var result: [ActivitySample] = []
        for offset in dayOffsets {
            let dayStart = utc.startOfDay(for: now.addingTimeInterval(TimeInterval(offset) * 86_400))
            let reset = dayStart.addingTimeInterval(resetGap)
            var timestamp = dayStart
            var used = 10.0
            result.append(ActivitySample(timestamp: timestamp, provider: provider, label: label,
                                         usedPercent: used, resetsAt: reset))
            for _ in 0..<ratesPerDay {
                timestamp = timestamp.addingTimeInterval(60)
                used += 1
                result.append(ActivitySample(timestamp: timestamp, provider: provider,
                                             label: label, usedPercent: used, resetsAt: reset))
            }
        }
        return result
    }

    /// One adjacent pair, isolated far enough in time from any other fixture
    /// in these tests that it cannot accidentally pair with them.
    /// `resetsAt` is anchored to the pair's own end time so the phase stays
    /// stable regardless of where `startOffset` places it on the calendar.
    private func pair(startOffset: TimeInterval, gap: TimeInterval, delta: Double,
                      provider: ProviderID = .claude, label: String = "5h",
                      resetGap: TimeInterval = 2.5 * 3600,
                      resetAdvanceBy: TimeInterval = 0) -> [ActivitySample] {
        let start = now.addingTimeInterval(startOffset)
        let end = start.addingTimeInterval(gap)
        let startReset = end.addingTimeInterval(resetGap)
        let endReset = startReset.addingTimeInterval(resetAdvanceBy)
        return [
            ActivitySample(timestamp: start, provider: provider, label: label,
                           usedPercent: 10, resetsAt: startReset),
            ActivitySample(timestamp: end, provider: provider, label: label,
                           usedPercent: 10 + delta, resetsAt: endReset),
        ]
    }

    private func currentSample(offset: TimeInterval, used: Double,
                               provider: ProviderID = .claude, label: String = "5h",
                               resetsAt: Date?) -> ActivitySample {
        ActivitySample(timestamp: now.addingTimeInterval(offset), provider: provider,
                       label: label, usedPercent: used, resetsAt: resetsAt)
    }
}
