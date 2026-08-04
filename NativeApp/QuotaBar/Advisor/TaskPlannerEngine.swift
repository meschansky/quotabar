import Foundation

/// Answers "can I finish this?" by simulating a task against each provider's
/// quota at the pace this user has actually been measured working.
///
/// It introduces no second notion of rate or capacity: rates come from
/// `AdvisorSummary.rates`, the general fallback from `AdvisorEngine.overallRate`,
/// and hours-remaining from `AdvisorEngine.capacity(window:rate:)`. Provider
/// availability arrives as the supplied snapshots, so nothing here enumerates
/// every known provider — when provider management lands, only the caller
/// changes.
///
/// Pure: it reads its inputs and writes nothing.
struct TaskPlannerEngine: Sendable {

    private let advisorEngine: AdvisorEngine

    init(advisorEngine: AdvisorEngine = AdvisorEngine()) {
        self.advisorEngine = advisorEngine
    }

    // MARK: - Validation

    func validate(_ request: TaskPlanRequest,
                  now: Date,
                  snapshots: [UsageSnapshot]) -> [TaskPlanRequestError] {
        var errors: [TaskPlanRequestError] = []

        if request.duration <= 0 { errors.append(.durationNotPositive) }
        if request.duration > TaskPlanLimits.maximumDuration {
            errors.append(.durationTooLong)
        }
        if !TaskPlanLimits.parallelSessions.contains(request.parallelSessions) {
            errors.append(.parallelSessionsOutOfRange)
        }

        var start = now
        if case .at(let requested) = request.start {
            if requested.timeIntervalSince(now) > TaskPlanLimits.maximumStartOffset {
                errors.append(.startTooFarAhead)
            }
            start = max(requested, now)
        }

        if let deadline = request.deadline {
            if deadline <= now {
                errors.append(.deadlineInPast)
            } else if deadline <= start {
                errors.append(.deadlineBeforeStart)
            }
        }

        if !snapshots.contains(where: \.hasUsableUsage) {
            errors.append(.noProvidersAvailable)
        }
        return errors
    }

    // MARK: - Planning

    func plan(_ request: TaskPlanRequest,
              snapshots: [UsageSnapshot],
              advisor: AdvisorSummary,
              now: Date) -> TaskPlan {
        let start = resolveStart(request.start, snapshots: snapshots, now: now)
        let errors = validate(request, now: now, snapshots: snapshots)
        guard errors.isEmpty else {
            return .rejected(request, errors: errors, start: start, now: now)
        }

        let fallbackRate = advisorEngine.overallRate(advisor.rates)
        var results = snapshots.map {
            evaluate($0, request: request, start: start,
                     rates: advisor.rates[$0.provider] ?? [:],
                     fallbackRate: fallbackRate, now: now)
        }

        // A provider that cannot finish now may still finish after its own
        // reset, so long as waiting does not itself miss the deadline.
        results = results.map { result in
            guard result.verdict != .fits, result.verdict != .unknown,
                  let snapshot = snapshots.first(where: {
                      $0.provider == result.provider
                  }),
                  let later = earliestWorkingStart(for: snapshot, request: request,
                                                   after: start, rates: advisor
                                                    .rates[result.provider] ?? [:],
                                                   fallbackRate: fallbackRate,
                                                   now: now)
            else { return result }
            return result.withSuggestedStart(later)
        }

        let order = Dictionary(uniqueKeysWithValues:
            snapshots.enumerated().map { ($0.element.provider, $0.offset) })
        let ranked = results.sorted {
            Self.precedes($0, $1, preferred: request.preferredProvider,
                          order: order)
        }

        let recommended = ranked.first {
            $0.isTrustworthy && ($0.verdict == .fits || $0.verdict == .tight)
        }
        let alternatives = ranked.filter { $0.provider != recommended?.provider }
        let fallback = recommended == nil ? nil : alternatives.first {
            $0.verdict == .fits || $0.verdict == .tight
        }

        return TaskPlan(
            request: request,
            resolvedStart: start,
            generatedAt: now,
            errors: [],
            recommended: recommended,
            alternatives: alternatives,
            fallback: fallback,
            waitSuggestion: Self.waitSuggestion(from: ranked),
            isLearning: advisor.taskSizes == nil,
            evidenceNote: Self.evidenceNote(ranked),
            assumptions: Self.assumptions(ranked, request: request,
                                          snapshots: snapshots))
    }

    // MARK: - Start resolution

    private func resolveStart(_ start: TaskPlanStart,
                              snapshots: [UsageSnapshot],
                              now: Date) -> Date {
        switch start {
        case .now:
            return now
        case .at(let requested):
            return max(requested, now)
        case .afterNextReset:
            // The earliest reset anywhere, so every provider is compared from
            // the same moment. With no known reset the scenario is simply now.
            let resets = snapshots.filter(\.hasUsableUsage)
                .flatMap(\.windows)
                .compactMap(\.resetsAt)
                .filter { $0 > now }
            return resets.min() ?? now
        }
    }

    // MARK: - Simulation

    /// One window's outcome, before the provider's windows are combined.
    private struct WindowOutcome {
        let label: String
        let verdict: TaskFitVerdict
        let remaining: Double?
        let capacityHours: Double?
        let bufferSeconds: TimeInterval?
        let crossesReset: Bool
        let resetAt: Date?
        let currentPercent: Double?
        let provenance: RateProvenance
        let reason: TaskFitReason?
    }

    private func evaluate(_ snapshot: UsageSnapshot,
                          request: TaskPlanRequest,
                          start: Date,
                          rates: [String: Double?],
                          fallbackRate: Double?,
                          now: Date) -> ProviderTaskResult {
        let finish = start.addingTimeInterval(request.duration)
        let approximate = snapshot.isApproximate

        guard snapshot.hasUsableUsage else {
            return ProviderTaskResult(
                provider: snapshot.provider, verdict: .unknown,
                expectedFinish: finish, requestedDuration: request.duration,
                usableCapacityHours: nil, expectedRemainingPercent: nil,
                currentPercent: nil, limitingWindowLabel: nil,
                crossesReset: false, resetAt: nil,
                rateProvenance: .unknown, quotaApproximate: approximate,
                isStale: snapshot.status == .stale, reason: .noUsableUsage,
                explanation: Self.explain(provider: snapshot.provider,
                                          verdict: .unknown,
                                          reason: .noUsableUsage,
                                          remaining: nil, approximate: approximate,
                                          provenance: .unknown),
                bufferSeconds: nil, suggestedStart: nil)
        }

        // A deadline is failed by the clock, not the quota, so it is decided
        // before any window is simulated.
        if let deadline = request.deadline, finish > deadline {
            let by = finish.timeIntervalSince(deadline)
            return ProviderTaskResult(
                provider: snapshot.provider, verdict: .doesNotFit,
                expectedFinish: finish, requestedDuration: request.duration,
                usableCapacityHours: nil, expectedRemainingPercent: nil,
                currentPercent: snapshot.windows.first?.usedPercent,
                limitingWindowLabel: nil, crossesReset: false, resetAt: nil,
                rateProvenance: .measured, quotaApproximate: approximate,
                isStale: snapshot.status == .stale,
                reason: .missesDeadline(bySeconds: by),
                explanation: Self.explain(provider: snapshot.provider,
                                          verdict: .doesNotFit,
                                          reason: .missesDeadline(bySeconds: by),
                                          remaining: nil, approximate: approximate,
                                          provenance: .measured),
                bufferSeconds: nil, suggestedStart: nil)
        }

        let outcomes = snapshot.windows.map {
            simulate(window: $0, request: request, start: start,
                     rate: rates.rate(for: $0.label), fallbackRate: fallbackRate,
                     now: now)
        }

        let verdict: TaskFitVerdict
        if outcomes.contains(where: { $0.verdict == .unknown }) {
            verdict = .unknown
        } else if outcomes.contains(where: { $0.verdict == .doesNotFit }) {
            verdict = .doesNotFit
        } else if outcomes.contains(where: { $0.verdict == .tight }) {
            verdict = .tight
        } else {
            verdict = .fits
        }

        // The window that decides the answer: the unknown one if any, the
        // failing one if any, otherwise the one left with least room.
        let limiting = outcomes.first { $0.verdict == .unknown }
            ?? outcomes.first { $0.verdict == .doesNotFit }
            ?? outcomes.min { ($0.remaining ?? .infinity) < ($1.remaining ?? .infinity)
                ? true : false }
            ?? outcomes.first

        let provenance: RateProvenance = outcomes.contains {
            $0.provenance == .unknown
        } ? .unknown : (outcomes.contains { $0.provenance == .estimated }
                        ? .estimated : .measured)

        return ProviderTaskResult(
            provider: snapshot.provider,
            verdict: verdict,
            expectedFinish: finish,
            requestedDuration: request.duration,
            usableCapacityHours: limiting?.capacityHours,
            expectedRemainingPercent: verdict == .unknown ? nil : limiting?.remaining,
            currentPercent: limiting?.currentPercent,
            limitingWindowLabel: limiting?.label,
            crossesReset: outcomes.contains(where: \.crossesReset),
            resetAt: outcomes.compactMap(\.resetAt).min(),
            rateProvenance: provenance,
            quotaApproximate: approximate,
            isStale: snapshot.status == .stale,
            reason: limiting?.reason,
            explanation: Self.explain(provider: snapshot.provider,
                                      verdict: verdict, reason: limiting?.reason,
                                      remaining: limiting?.remaining,
                                      approximate: approximate,
                                      provenance: provenance),
            bufferSeconds: limiting?.bufferSeconds,
            suggestedStart: nil)
    }

    private func simulate(window: UsageWindow,
                          request: TaskPlanRequest,
                          start: Date,
                          rate measured: Double?,
                          fallbackRate: Double?,
                          now: Date) -> WindowOutcome {
        let provenance: RateProvenance
        let baseRate: Double?
        if let measured, measured > 0 {
            baseRate = measured
            provenance = .measured
        } else if measured == nil, let fallbackRate, fallbackRate > 0 {
            // Never measured here: borrow how fast this user generally works.
            baseRate = fallbackRate
            provenance = .estimated
        } else {
            // Either no rate at all, or a measured rate of zero — which would
            // make capacity infinite rather than unknown if it were trusted.
            baseRate = nil
            provenance = .unknown
        }

        guard let rate = baseRate else {
            return WindowOutcome(label: window.label, verdict: .unknown,
                                 remaining: nil, capacityHours: nil,
                                 bufferSeconds: nil, crossesReset: false,
                                 resetAt: nil,
                                 currentPercent: window.usedPercent,
                                 provenance: provenance, reason: .rateNotMeasured)
        }

        let simulated = rate * Double(request.parallelSessions)
        let taskHours = request.duration / 3_600

        // Starting after a reset that has not happened yet means starting on a
        // fresh window: the usage reported now will be gone by then. Without
        // this, "start after the reset" would be simulated against today's
        // spent quota and could never turn a miss into a fit.
        var startingUsage = window.usedPercent
        var startsAfterReset = false
        if let resetsAt = window.resetsAt, resetsAt > now, resetsAt <= start {
            startingUsage = 0
            startsAfterReset = true
        }

        let capacityHours = max(0, 100 - startingUsage) / simulated

        var projected: Double
        var crossesReset = startsAfterReset
        var resetInsideTask: Date?

        if let resetsAt = window.resetsAt, resetsAt > start,
           resetsAt < start.addingTimeInterval(request.duration) {
            resetInsideTask = resetsAt
            let hoursBeforeReset = resetsAt.timeIntervalSince(start) / 3_600
            let atReset = startingUsage + simulated * hoursBeforeReset
            if atReset > 100 {
                return WindowOutcome(label: window.label, verdict: .doesNotFit,
                                     remaining: nil, capacityHours: capacityHours,
                                     bufferSeconds: nil, crossesReset: true,
                                     resetAt: resetsAt,
                                     currentPercent: startingUsage,
                                     provenance: provenance,
                                     reason: .exhaustsBeforeReset)
            }
            // The refill is assumed only because its time is known. A second
            // one is not, so the simulation stops asking after this.
            crossesReset = true
            projected = simulated * (taskHours - hoursBeforeReset)
        } else {
            projected = startingUsage + simulated * taskHours
        }

        guard projected <= 100 else {
            let dryAfterHours = max(0, 100 - startingUsage) / simulated
            let shortfall = request.duration - dryAfterHours * 3_600
            return WindowOutcome(
                label: window.label, verdict: .doesNotFit, remaining: nil,
                capacityHours: capacityHours, bufferSeconds: nil,
                crossesReset: crossesReset, resetAt: resetInsideTask,
                currentPercent: startingUsage, provenance: provenance,
                reason: .exhaustsBeforeFinish(shortfallSeconds: max(0, shortfall)))
        }

        let remaining = 100 - projected
        let buffer = remaining / simulated * 3_600
        let isTight = remaining < TaskPlanLimits.tightRemainingPercent
            || buffer < TaskPlanLimits.tightBufferMinutes * 60
        return WindowOutcome(label: window.label,
                             verdict: isTight ? .tight : .fits,
                             remaining: remaining, capacityHours: capacityHours,
                             bufferSeconds: buffer, crossesReset: crossesReset,
                             resetAt: resetInsideTask,
                             currentPercent: startingUsage,
                             provenance: provenance, reason: nil)
    }

    /// The earliest of this provider's own resets from which the task fits.
    private func earliestWorkingStart(for snapshot: UsageSnapshot,
                                      request: TaskPlanRequest,
                                      after start: Date,
                                      rates: [String: Double?],
                                      fallbackRate: Double?,
                                      now: Date) -> Date? {
        let horizon = now.addingTimeInterval(TaskPlanLimits.waitHorizon)
        let candidates = snapshot.windows
            .compactMap(\.resetsAt)
            .filter { $0 > start && $0 <= horizon }
            .sorted()

        for candidate in candidates {
            if let deadline = request.deadline,
               candidate.addingTimeInterval(request.duration) > deadline {
                // Waiting that misses the deadline is not advice worth giving.
                continue
            }
            let outcome = evaluate(snapshot, request: request, start: candidate,
                                   rates: rates, fallbackRate: fallbackRate,
                                   now: now)
            if outcome.verdict == .fits { return candidate }
        }
        return nil
    }

    // MARK: - Ranking

    private static func rankClass(_ result: ProviderTaskResult) -> Int {
        switch result.verdict {
        case .fits: return result.isTrustworthy ? 0 : 2
        case .tight: return result.isTrustworthy ? 1 : 2
        case .unknown: return 3
        case .doesNotFit: return 4
        }
    }

    private static func precedes(_ left: ProviderTaskResult,
                                 _ right: ProviderTaskResult,
                                 preferred: ProviderID?,
                                 order: [ProviderID: Int]) -> Bool {
        let leftClass = rankClass(left), rightClass = rankClass(right)
        if leftClass != rightClass { return leftClass < rightClass }

        // Within a disclosed class, a measured quota still beats an inferred
        // one: borrowing a pace is a smaller leap than inferring the quota
        // itself, so Grok-with-a-borrowed-rate outranks Gemini.
        if left.quotaApproximate != right.quotaApproximate {
            return !left.quotaApproximate
        }

        let leftRoom = left.expectedRemainingPercent ?? -1
        let rightRoom = right.expectedRemainingPercent ?? -1
        if leftRoom != rightRoom { return leftRoom > rightRoom }

        if left.crossesReset != right.crossesReset { return !left.crossesReset }

        if let preferred, left.provider != right.provider {
            if left.provider == preferred { return true }
            if right.provider == preferred { return false }
        }

        return (order[left.provider] ?? .max) < (order[right.provider] ?? .max)
    }

    private static func waitSuggestion(
        from ranked: [ProviderTaskResult]
    ) -> WaitSuggestion? {
        guard let candidate = ranked.first(where: { $0.suggestedStart != nil }),
              let start = candidate.suggestedStart else { return nil }
        return WaitSuggestion(provider: candidate.provider, start: start,
                              additionalCapacityHours: candidate.usableCapacityHours)
    }

    // MARK: - Wording

    private static func explain(provider: ProviderID,
                                verdict: TaskFitVerdict,
                                reason: TaskFitReason?,
                                remaining: Double?,
                                approximate: Bool,
                                provenance: RateProvenance) -> String {
        let name = provider.displayName

        if approximate {
            return "\(name)'s usage is inferred, so QuotaBar cannot confirm "
                + "that this task will fit."
        }

        switch reason {
        case .noUsableUsage:
            return "QuotaBar has no usable reading from \(name)."
        case .rateNotMeasured:
            return "QuotaBar has not measured \(name)'s pace yet."
        case .missesDeadline(let by):
            return "\(name) would finish about \(UsageCoordinator.proseDuration(by)) "
                + "after your deadline."
        case .exhaustsBeforeReset:
            return "\(name) is projected to run out before its window resets."
        case .exhaustsBeforeFinish(let shortfall):
            return "\(name) is projected to run out about "
                + "\(UsageCoordinator.proseDuration(shortfall)) before completion."
        case .quotaApproximate, .none:
            break
        }

        if provenance == .estimated {
            return "\(name) may fit, but its rate is estimated from your other "
                + "providers."
        }

        let percent = Int(Statistics.roundHalfToEven(remaining ?? 0))
        switch verdict {
        case .tight:
            return "\(name) should finish this task, but with only about "
                + "\(percent)% to spare."
        case .fits:
            return "\(name) should finish this task with approximately "
                + "\(percent)% remaining."
        case .unknown, .doesNotFit:
            return "QuotaBar cannot confirm that \(name) will finish this task."
        }
    }

    private static func evidenceNote(_ results: [ProviderTaskResult]) -> String? {
        let measured = results.filter { $0.rateProvenance == .measured && !$0.quotaApproximate }
        let estimated = results.filter { $0.rateProvenance == .estimated }
        guard !measured.isEmpty || !estimated.isEmpty else { return nil }

        var parts: [String] = []
        if !measured.isEmpty {
            parts.append("Rates for \(list(measured.map(\.provider))) are measured")
        }
        if !estimated.isEmpty {
            parts.append("\(list(estimated.map(\.provider))) "
                         + "\(estimated.count == 1 ? "uses" : "use") your general pace")
        }
        return parts.joined(separator: "; ") + "."
    }

    private static func assumptions(_ results: [ProviderTaskResult],
                                    request: TaskPlanRequest,
                                    snapshots: [UsageSnapshot]) -> [String] {
        var lines: [String] = []

        for result in results where result.crossesReset {
            lines.append("Assumes \(result.provider.displayName)'s usage returns "
                         + "to 0% at its next reset.")
        }
        if request.parallelSessions > 1 {
            lines.append("Assumes \(request.parallelSessions) sessions running at "
                         + "your measured pace.")
        }
        if let preferred = request.preferredProvider,
           !snapshots.contains(where: { $0.provider == preferred && $0.hasUsableUsage }) {
            lines.append("\(preferred.displayName) is not reporting usage, so it "
                         + "was left out of this plan.")
        }
        return lines
    }

    private static func list(_ providers: [ProviderID]) -> String {
        let names = providers.map(\.displayName)
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return names.joined(separator: " and ")
        default: return names.dropLast().joined(separator: ", ")
            + " and " + names[names.count - 1]
        }
    }
}

private extension ProviderTaskResult {
    func withSuggestedStart(_ start: Date) -> ProviderTaskResult {
        ProviderTaskResult(
            provider: provider, verdict: verdict, expectedFinish: expectedFinish,
            requestedDuration: requestedDuration,
            usableCapacityHours: usableCapacityHours,
            expectedRemainingPercent: expectedRemainingPercent,
            currentPercent: currentPercent,
            limitingWindowLabel: limitingWindowLabel, crossesReset: crossesReset,
            resetAt: resetAt,
            rateProvenance: rateProvenance, quotaApproximate: quotaApproximate,
            isStale: isStale, reason: reason, explanation: explanation,
            bufferSeconds: bufferSeconds, suggestedStart: start)
    }
}
