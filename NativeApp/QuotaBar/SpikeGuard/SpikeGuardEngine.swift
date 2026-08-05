import Foundation

/// Where one window's guard currently sits. `disabled` covers everything
/// this feature never watches at all (an approximate window, a provider
/// other than Claude/Codex); every other case can only be reached once the
/// window is genuinely in scope.
enum SpikeGuardPhase: String, Codable, CaseIterable, Sendable {
    case disabled, warmingUp, normal, watching, active, cooldown, unavailable
}

/// What the user has told the guard to do about the current event. Set
/// externally (by whatever surfaces the notification), then honoured by the
/// next `evaluate` call that receives it back on the tracker.
enum SpikeGuardUserAction: String, Codable, Sendable {
    case none, expected, remind, silenceUntilReset
}

/// An alternative worth suggesting while one provider is spiking.
struct SpikeGuardRecommendation: Equatable, Sendable {
    let alternative: RankedProvider?
    let shouldReviewParallelWork: Bool
}

/// A single point-in-time read of one window's guard state, independent of
/// whatever the tracker is doing underneath it.
struct SpikeGuardAssessment: Equatable, Sendable {
    let key: SpikeWindowKey
    let phase: SpikeGuardPhase
    let observedRate: Double?
    let baselineMedianRate: Double?
    let baselineP90Rate: Double?
    let multiplier: Double?
    let consumedPercent: Double?
    let observedSpan: TimeInterval?
    let projectedPercentIn30Minutes: Double?
    let sessionCount: Int
    let projectCount: Int
    let dominantCategory: ActivityCategory?
    let recommendation: SpikeGuardRecommendation?
}

/// Everything `SpikeGuardEngine.evaluate` needs for one window on one
/// refresh. Every field here is already computed by the caller — this type
/// carries no I/O of its own.
struct SpikeGuardEvaluationInput: Equatable, Sendable {
    let key: SpikeWindowKey
    let window: UsageWindow
    let baseline: SpikeBaseline?
    let observation: SpikeObservation?
    let evidenceSucceeded: Bool
    let evidenceIsFresh: Bool
    let sessionCount: Int
    let projectCount: Int
    let dominantCategory: ActivityCategory?
    let recommendation: SpikeGuardRecommendation?
    let now: Date
}

/// The state carried between evaluations of one `SpikeWindowKey`. Opaque to
/// callers beyond `action`/`remindAt`, which they may set between calls to
/// steer the next notification.
struct SpikeGuardTracker: Equatable, Sendable {
    let key: SpikeWindowKey
    var watchingSince: Date?
    var lastEvaluatedAt: Date
    var eventID: UUID?
    var didNotify = false
    var belowRearmCount = 0
    var action: SpikeGuardUserAction = .none
    var remindAt: Date?
}

/// The result of one evaluation: the current read, the tracker to pass into
/// the next one, and whether this particular call warrants a notification.
struct SpikeGuardEvaluation: Equatable, Sendable {
    let assessment: SpikeGuardAssessment
    let tracker: SpikeGuardTracker?
    let shouldNotify: Bool
}

/// The pure, hysteretic state machine that turns a baseline and an
/// in-progress observation into a guard phase — watching a first anomalous
/// read, only escalating to an active, notifying event once it has sustained
/// for `SpikeGuardLimits.sustainDuration`, and only closing it again once the
/// rate has fallen back near normal for two evaluations in a row. No I/O: the
/// same input and tracker always produce the same evaluation.
struct SpikeGuardEngine: Sendable {
    private static let alertableProviders: Set<ProviderID> = [.claude, .codex]

    func evaluate(input: SpikeGuardEvaluationInput, tracker rawTracker: SpikeGuardTracker?)
        -> SpikeGuardEvaluation {
        // A different window identity (including a moved reset) invalidates
        // whatever the tracker remembers — never carry state across it.
        let tracker = rawTracker?.key == input.key ? rawTracker : nil

        guard !input.window.approximate, Self.alertableProviders.contains(input.key.provider) else {
            return SpikeGuardEvaluation(assessment: makeAssessment(phase: .disabled, input: input),
                                        tracker: nil, shouldNotify: false)
        }
        guard input.evidenceSucceeded else {
            return SpikeGuardEvaluation(assessment: makeAssessment(phase: .unavailable, input: input),
                                        tracker: tracker, shouldNotify: false)
        }
        guard let baseline = input.baseline else {
            return SpikeGuardEvaluation(assessment: makeAssessment(phase: .warmingUp, input: input),
                                        tracker: tracker, shouldNotify: false)
        }
        guard let observation = input.observation else {
            return SpikeGuardEvaluation(assessment: makeAssessment(phase: .normal, input: input),
                                        tracker: tracker, shouldNotify: false)
        }

        guard isFresh(input: input, baseline: baseline, observation: observation, tracker: tracker)
        else {
            return SpikeGuardEvaluation(
                assessment: makeAssessment(phase: derivedPhase(tracker: tracker), input: input),
                tracker: tracker, shouldNotify: false)
        }

        let (phase, next, shouldNotify) = advance(input: input, baseline: baseline,
                                                   observation: observation, tracker: tracker)
        return SpikeGuardEvaluation(assessment: makeAssessment(phase: phase, input: input),
                                    tracker: next, shouldNotify: shouldNotify)
    }

    /// The first enabled, measured, non-approximate provider with spare
    /// capacity other than the one that is spiking.
    static func recommendation(spiking provider: ProviderID, ranked: [RankedProvider],
                               sessionCount: Int, enabled: Set<ProviderID>) -> SpikeGuardRecommendation {
        let alternative = ranked.first {
            $0.provider != provider && enabled.contains($0.provider)
                && !$0.approximate && $0.capacityHours > 0
        }
        return SpikeGuardRecommendation(alternative: alternative,
                                        shouldReviewParallelWork: sessionCount > 1)
    }

    // MARK: - State machine

    private func advance(input: SpikeGuardEvaluationInput, baseline: SpikeBaseline,
                         observation: SpikeObservation, tracker: SpikeGuardTracker?)
        -> (SpikeGuardPhase, SpikeGuardTracker, Bool) {
        let threshold = max(SpikeGuardLimits.multiplier * baseline.medianRate,
                            SpikeGuardLimits.highNormalMultiplier * baseline.p90Rate,
                            SpikeGuardLimits.absoluteRateFloor)
        let isAnomalous = observation.rate >= threshold
            && observation.consumedPercent >= SpikeGuardLimits.minimumImpactPercent
        let suppressed = tracker?.action == .expected || tracker?.action == .silenceUntilReset

        guard var current = tracker, current.eventID != nil else {
            guard isAnomalous else {
                return (.normal, freshTracker(input: input, carryingFrom: tracker), false)
            }
            var started = freshTracker(input: input, carryingFrom: tracker)
            started.watchingSince = input.now
            started.eventID = UUID()
            return (.watching, started, false)
        }
        current.lastEvaluatedAt = input.now

        if !current.didNotify {
            guard isAnomalous else {
                return (.normal, closedTracker(current), false)
            }
            let elapsed = input.now.timeIntervalSince(current.watchingSince ?? input.now)
            guard elapsed >= SpikeGuardLimits.sustainDuration else {
                return (.watching, current, false)
            }
            current.didNotify = true
            return (.active, current, !suppressed && input.evidenceIsFresh)
        }

        // Already active: any reading at or above the rearm threshold breaks
        // consecutivity, so two below-rearm reads only close the event when
        // they are back-to-back. An anomalous read resetting the counter is
        // just the general case of "not below rearm".
        if observation.rate < SpikeGuardLimits.rearmMultiplier * baseline.medianRate {
            current.belowRearmCount += 1
        } else {
            current.belowRearmCount = 0
        }
        if current.belowRearmCount >= 2 {
            return (.normal, closedTracker(current), false)
        }
        if current.belowRearmCount == 1 {
            return (.cooldown, current, false)
        }

        if current.action == .remind, input.evidenceIsFresh,
           let remindAt = current.remindAt, input.now >= remindAt {
            current.remindAt = nil
            return (.active, current, true)
        }
        return (.active, current, false)
    }

    /// The phase a tracker was last left in, reconstructed from its own
    /// fields — used when an evaluation gets discarded and the caller needs
    /// the state to read as if nothing happened, and by the coordinator when
    /// persisting an open event, where the assessment's phase may say the
    /// window could not be judged this time while the tracker still knows the
    /// event fired.
    func derivedPhase(tracker: SpikeGuardTracker?) -> SpikeGuardPhase {
        guard let tracker, tracker.eventID != nil else { return .normal }
        if tracker.belowRearmCount >= 1 { return .cooldown }
        return tracker.didNotify ? .active : .watching
    }

    /// Rejects a backward clock or any non-finite number the anomaly math
    /// would otherwise have to reason about.
    private func isFresh(input: SpikeGuardEvaluationInput, baseline: SpikeBaseline,
                         observation: SpikeObservation, tracker: SpikeGuardTracker?) -> Bool {
        if let tracker, input.now < tracker.lastEvaluatedAt { return false }
        let numbers = [input.window.usedPercent, observation.rate, observation.consumedPercent,
                       baseline.medianRate, baseline.p90Rate]
        return numbers.allSatisfy(\.isFinite)
    }

    /// `.silenceUntilReset` outlives its event — it is only cleared by a
    /// changed `SpikeWindowKey` — so it is the only action a closed or
    /// event-less tracker carries forward.
    private func persistedAction(_ tracker: SpikeGuardTracker?) -> (SpikeGuardUserAction, Date?) {
        guard let tracker, tracker.action == .silenceUntilReset else { return (.none, nil) }
        return (.silenceUntilReset, nil)
    }

    private func freshTracker(input: SpikeGuardEvaluationInput,
                              carryingFrom tracker: SpikeGuardTracker?) -> SpikeGuardTracker {
        let (action, remindAt) = persistedAction(tracker)
        return SpikeGuardTracker(key: input.key, watchingSince: nil, lastEvaluatedAt: input.now,
                                 eventID: nil, didNotify: false, belowRearmCount: 0,
                                 action: action, remindAt: remindAt)
    }

    private func closedTracker(_ current: SpikeGuardTracker) -> SpikeGuardTracker {
        let (action, remindAt) = persistedAction(current)
        return SpikeGuardTracker(key: current.key, watchingSince: nil,
                                 lastEvaluatedAt: current.lastEvaluatedAt, eventID: nil,
                                 didNotify: false, belowRearmCount: 0, action: action,
                                 remindAt: remindAt)
    }

    // MARK: - Assessment

    private func makeAssessment(phase: SpikeGuardPhase,
                                input: SpikeGuardEvaluationInput) -> SpikeGuardAssessment {
        SpikeGuardAssessment(
            key: input.key, phase: phase,
            observedRate: input.observation?.rate,
            baselineMedianRate: input.baseline?.medianRate,
            baselineP90Rate: input.baseline?.p90Rate,
            multiplier: multiplier(baseline: input.baseline, observation: input.observation),
            consumedPercent: input.observation?.consumedPercent,
            observedSpan: input.observation.map { $0.endedAt.timeIntervalSince($0.startedAt) },
            projectedPercentIn30Minutes: projectedPercent(window: input.window,
                                                          observation: input.observation),
            sessionCount: input.sessionCount, projectCount: input.projectCount,
            dominantCategory: input.dominantCategory, recommendation: input.recommendation)
    }

    private func multiplier(baseline: SpikeBaseline?, observation: SpikeObservation?) -> Double? {
        guard let baseline, let observation else { return nil }
        return observation.rate / max(baseline.medianRate, SpikeGuardLimits.absoluteRateFloor)
    }

    private func projectedPercent(window: UsageWindow, observation: SpikeObservation?) -> Double? {
        guard let observation else { return nil }
        return min(100, max(0, window.usedPercent + observation.rate * 0.5))
    }
}
