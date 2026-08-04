import Foundation

/// Turns `SubscriptionEngine`'s verdicts into advice a person can act on,
/// together with the evidence behind each one.
///
/// It does not re-judge anything: the verdict, its thresholds and its minimum
/// evidence all remain that engine's. What this adds is confidence, a quiet-
/// period streak, renewal awareness, and the discipline that money is only
/// ever stated for a cancellation — the one verdict whose saving needs no
/// guess about what a cheaper plan would cost.
struct SubscriptionValueEngine: Sendable {

    init() {}

    func assess(rows: [SubscriptionRow],
                periods: [String: PeriodTracker],
                plans: [ProviderID: SubscriptionPlan],
                approximateProviders: Set<ProviderID>,
                now: Date) -> SubscriptionValueSummary {

        let assessments = rows.map { row in
            Self.assess(row, periods: periods, plan: plans[row.provider],
                        approximate: approximateProviders.contains(row.provider),
                        now: now)
        }

        // Adding unlike currencies would invent a conversion rate.
        let priced = assessments.compactMap { assessment -> (Decimal, String)? in
            guard let cost = assessment.monthlyCost else { return nil }
            return (cost, assessment.currency ?? SubscriptionPlan.defaultCurrency)
        }
        let currencies = Set(priced.map(\.1))
        let total = priced.isEmpty || currencies.count > 1
            ? nil
            : priced.reduce(Decimal.zero) { $0 + $1.0 }

        // Only a cancellation with enough evidence behind it is worth banking.
        let bankable = assessments.filter {
            $0.action == .considerCancelling
                && SubscriptionValueLimits.bankableConfidence.contains($0.confidence)
        }.compactMap { assessment -> (Decimal, String)? in
            guard let recoverable = assessment.monthlyRecoverable else { return nil }
            return (recoverable,
                    assessment.currency ?? SubscriptionPlan.defaultCurrency)
        }
        let bankableCurrencies = Set(bankable.map(\.1))
        let recoverable = bankable.isEmpty || bankableCurrencies.count > 1
            ? nil
            : bankable.reduce(Decimal.zero) { $0 + $1.0 }

        return SubscriptionValueSummary(
            totalMonthly: total,
            currency: total == nil ? nil : currencies.first,
            recoverableMonthly: recoverable,
            potentialAnnual: recoverable.map { $0 * 12 },
            learningCount: assessments.filter { $0.confidence == .learning }.count,
            assessments: assessments)
    }

    // MARK: - One provider

    private static func assess(_ row: SubscriptionRow,
                               periods: [String: PeriodTracker],
                               plan: SubscriptionPlan?,
                               approximate: Bool,
                               now: Date) -> SubscriptionValueAssessment {
        let confidence = confidence(periods: row.periods, approximate: approximate)
        let action = action(for: row.verdict)
        let tracker = periods[SubscriptionEngine.key(provider: row.provider,
                                                     label: row.label)]
        let streak = lowUsageStreak(tracker?.done ?? [])

        // Money appears for a cancellation and nowhere else.
        let recoverable = action == .considerCancelling ? plan?.monthlyCost : nil

        return SubscriptionValueAssessment(
            provider: row.provider,
            verdict: row.verdict,
            confidence: confidence,
            completedPeriods: row.periods,
            averageUtilisation: row.average,
            peakUtilisation: row.peak,
            lowUsageStreak: streak,
            planName: plan?.name,
            monthlyCost: plan?.monthlyCost,
            currency: plan?.currency,
            renewalDate: plan?.renewalDate,
            renewalText: renewalText(plan?.renewalDate, now: now),
            monthlyRecoverable: recoverable,
            potentialAnnualSaving: recoverable.map { $0 * 12 },
            evidence: evidence(row, streak: streak, confidence: confidence),
            action: action,
            limitation: limitation(confidence: confidence, approximate: approximate,
                                   row: row, plan: plan))
    }

    static func confidence(periods: Int, approximate: Bool) -> EvidenceConfidence {
        let base: EvidenceConfidence
        if periods < SubscriptionEngine.minimumPeriods {
            base = .learning
        } else if periods <= SubscriptionValueLimits.lowConfidenceMax {
            base = .low
        } else if periods <= SubscriptionValueLimits.mediumConfidenceMax {
            base = .medium
        } else {
            base = .high
        }
        // Inferred usage cannot become strong evidence however long it runs.
        guard approximate else { return base }
        return base == .learning ? .learning : .low
    }

    private static func action(for verdict: SubscriptionVerdict) -> ValueAction {
        switch verdict {
        case .unknown: .needsData
        case .cancel: .considerCancelling
        case .downgrade: .review
        // Recommending an upgrade would need the price of a larger plan, which
        // QuotaBar does not have and will not guess. The evidence line states
        // the ceiling instead.
        case .keep, .upgrade: .keep
        }
    }

    /// Consecutive quiet periods counted from the newest backwards, stopping at
    /// the first period at or above the engine's own cancellation threshold.
    static func lowUsageStreak(_ done: [CompletedPeriod]) -> Int {
        var streak = 0
        for period in done.reversed() {
            guard period.peak < SubscriptionEngine.cancelPercent else { break }
            streak += 1
        }
        return streak
    }

    private static func renewalText(_ date: Date?, now: Date) -> String? {
        // A date that has passed shows nothing rather than a negative
        // countdown, and no renewal is ever inferred from usage.
        guard let date, date > now else { return nil }
        return "renews in \(UsageCoordinator.shortDuration(date.timeIntervalSince(now)))"
    }

    private static func evidence(_ row: SubscriptionRow,
                                 streak: Int,
                                 confidence: EvidenceConfidence) -> [String] {
        var lines: [String] = []

        if row.periods > 0 {
            lines.append("\(row.periods) completed "
                         + "\(row.periods == 1 ? "period" : "periods") measured.")
        }
        if let peak = row.peak {
            let rounded = Int(Statistics.roundHalfToEven(peak))
            lines.append(row.verdict == .upgrade
                         ? "Peaked at \(rounded)% — close to the plan's ceiling."
                         : "Highest use in any period was \(rounded)%.")
        }
        if let average = row.average, row.peak != nil {
            lines.append("Typical period peaked around "
                         + "\(Int(Statistics.roundHalfToEven(average)))%.")
        }
        if streak > 0 {
            lines.append("\(streak) consecutive "
                         + "\(streak == 1 ? "period" : "periods") below "
                         + "\(Int(SubscriptionEngine.cancelPercent))%.")
        }
        if confidence == .learning {
            lines.append("Not enough completed periods to judge this plan yet.")
        }
        return lines
    }

    private static func limitation(confidence: EvidenceConfidence,
                                   approximate: Bool,
                                   row: SubscriptionRow,
                                   plan: SubscriptionPlan?) -> String? {
        if approximate {
            return "\(row.provider.displayName)'s usage is inferred, so this "
                + "cannot become strong evidence."
        }
        if confidence == .learning {
            return "QuotaBar judges a plan only after "
                + "\(SubscriptionEngine.minimumPeriods) completed periods."
        }
        if plan?.monthlyCost == nil {
            return "Add this plan's price in Settings to see what it costs you."
        }
        if row.verdict == .downgrade {
            return "QuotaBar does not know what a smaller plan costs, so it "
                + "states no saving."
        }
        return nil
    }
}
