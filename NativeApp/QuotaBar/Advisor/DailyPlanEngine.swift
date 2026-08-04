import Foundation

/// Turns today's goal into an allocation of the capacity that actually exists.
///
/// Two rules carry this feature's credibility. A provider's capacity is its
/// tightest window, never the sum of its windows — otherwise a weekly
/// allowance would be counted again inside a five-hour one. And only measured,
/// non-inferred capacity is called covered: a borrowed pace is reported apart
/// from the confirmed total, and an inferred quota is not counted at all.
struct DailyPlanEngine: Sendable {

    private let advisorEngine: AdvisorEngine

    init(advisorEngine: AdvisorEngine = AdvisorEngine()) {
        self.advisorEngine = advisorEngine
    }

    /// One provider's usable hours today, and how far they can be trusted.
    private struct Candidate {
        let provider: ProviderID
        let hours: Double
        let provenance: RateProvenance
    }

    func plan(userTargetHours: Double?,
              snapshots: [UsageSnapshot],
              forecasts: [ProviderID: [UsageForecast]],
              advisor: AdvisorSummary,
              now: Date,
              calendar: Calendar) -> DailyPlan {

        let (target, source) = Self.target(userTargetHours, advisor: advisor)
        let hoursLeftToday = Self.hoursRemainingInDay(now: now, calendar: calendar)
        let fallbackRate = advisorEngine.overallRate(advisor.rates)

        var confirmed: [Candidate] = []
        var estimatedHours: Double = 0

        for snapshot in snapshots where snapshot.hasUsableUsage {
            // An inferred quota cannot back a plan, so it is not offered as one.
            guard !snapshot.isApproximate else { continue }

            let measured = advisor.rates[snapshot.provider] ?? [:]
            var effective: [String: Double?] = [:]
            var borrowed = false
            for window in snapshot.windows {
                if let rate = measured.rate(for: window.label), rate > 0 {
                    effective.setRate(rate, for: window.label)
                } else {
                    borrowed = true
                    effective.setRate(fallbackRate, for: window.label)
                }
            }

            guard let hours = advisorEngine.providerCapacity(
                windows: snapshot.windows, rates: effective), hours > 0
            else { continue }

            if borrowed {
                estimatedHours += hours
            } else {
                confirmed.append(Candidate(provider: snapshot.provider,
                                           hours: hours, provenance: .measured))
            }
        }

        // Largest first, which also means the fewest provider switches: the day
        // fills from one provider until its capacity runs out.
        let order = Dictionary(uniqueKeysWithValues:
            snapshots.enumerated().map { ($0.element.provider, $0.offset) })
        let ranked = confirmed.sorted {
            $0.hours == $1.hours
                ? (order[$0.provider] ?? .max) < (order[$1.provider] ?? .max)
                : $0.hours > $1.hours
        }

        var allocations: [DailyPlanAllocation] = []
        var remaining = min(target, hoursLeftToday)
        for candidate in ranked where remaining > 0 {
            let hours = min(candidate.hours, remaining)
            guard hours > 0 else { continue }
            allocations.append(DailyPlanAllocation(
                provider: candidate.provider,
                hours: hours,
                startsAfterReset: nil,
                provenance: candidate.provenance,
                reason: allocations.isEmpty
                    ? "most measured capacity right now"
                    : "picks up when \(allocations[allocations.count - 1].provider.displayName) runs out"))
            remaining -= hours
        }

        let covered = allocations.reduce(0) { $0 + $1.hours }
        let resets = Self.resets(snapshots: snapshots, now: now,
                                 calendar: calendar)
        let atRisk = snapshots.filter(\.hasUsableUsage).compactMap { snapshot in
            (forecasts[snapshot.provider] ?? []).contains { $0.state == .unsafe }
                ? snapshot.provider : nil
        }

        return DailyPlan(
            targetHours: target,
            targetSource: source,
            recommendedNow: allocations.first?.provider,
            allocations: allocations,
            coveredHours: covered,
            unmetHours: max(0, target - covered),
            estimatedOnlyHours: estimatedHours,
            upcomingResets: resets,
            atRiskProviders: atRisk,
            isLearning: advisor.taskSizes == nil,
            explanation: Self.explain(allocations: allocations,
                                      unmet: max(0, target - covered),
                                      estimated: estimatedHours,
                                      resets: resets))
    }

    // MARK: - Pieces

    private static func target(_ user: Double?,
                               advisor: AdvisorSummary) -> (Double, DailyGoalSource) {
        if let user {
            return (min(max(user, DailyGoalLimits.range.lowerBound),
                        DailyGoalLimits.range.upperBound), .user)
        }
        if let learned = advisor.taskSizes?[TaskSize.feature], learned > 0 {
            return (min(max(learned, DailyGoalLimits.range.lowerBound),
                        DailyGoalLimits.range.upperBound), .learned)
        }
        return (DailyGoalLimits.fallbackHours, .fallback)
    }

    private static func hoursRemainingInDay(now: Date,
                                            calendar: Calendar) -> Double {
        guard let endOfDay = calendar.date(byAdding: .day, value: 1,
                                           to: calendar.startOfDay(for: now))
        else { return 0 }
        return max(0, endOfDay.timeIntervalSince(now) / 3_600)
    }

    private static func resets(snapshots: [UsageSnapshot],
                               now: Date,
                               calendar: Calendar) -> [DailyPlanReset] {
        guard let endOfDay = calendar.date(byAdding: .day, value: 1,
                                           to: calendar.startOfDay(for: now))
        else { return [] }
        return snapshots.filter(\.hasUsableUsage)
            .flatMap { snapshot in
                snapshot.windows.compactMap { window -> DailyPlanReset? in
                    guard let at = window.resetsAt, at > now, at < endOfDay
                    else { return nil }
                    return DailyPlanReset(
                        id: "\(snapshot.provider.rawValue)|\(window.id)",
                        provider: snapshot.provider,
                        windowLabel: window.label, at: at)
                }
            }
            .sorted { $0.at < $1.at }
    }

    private static func explain(allocations: [DailyPlanAllocation],
                                unmet: Double,
                                estimated: Double,
                                resets: [DailyPlanReset]) -> [String] {
        var lines: [String] = []

        if let first = allocations.first {
            lines.append("Use \(first.provider.displayName) for the next "
                         + "\(hours(first.hours)).")
        }
        for allocation in allocations.dropFirst() {
            lines.append("Then \(allocation.provider.displayName) for "
                         + "\(hours(allocation.hours)).")
        }
        if let reset = resets.first {
            lines.append("\(reset.provider.displayName)'s "
                         + "\(UsageWindow.spokenName(for: reset.windowLabel)) "
                         + "resets later today.")
        }
        if unmet > 0 {
            lines.append("Approximately \(hours(unmet)) of today's goal is not "
                         + "covered by currently measurable capacity.")
        }
        if estimated > 0 {
            lines.append("A further \(hours(estimated)) rests on a borrowed "
                         + "pace and is not counted above.")
        }
        if allocations.isEmpty && unmet > 0 {
            lines.append("No provider is reporting capacity QuotaBar can plan "
                         + "against right now.")
        }
        return lines
    }

    private static func hours(_ value: Double) -> String {
        UsageCoordinator.shortDuration(value * 3_600)
    }
}
