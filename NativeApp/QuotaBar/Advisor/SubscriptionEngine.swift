import Foundation

/// Tracks peak usage per billing period and turns that into a verdict on
/// whether each subscription earns its price.
///
/// Period peaks are kept indefinitely while raw samples expire after two weeks,
/// so the verdict sharpens over months from data that costs almost nothing.
struct SubscriptionEngine: Sendable {

    /// Completed periods kept per provider/window.
    static let periodCap = 60
    /// Reset times jitter; only an advance beyond this rolls the period over.
    static let periodMatch: TimeInterval = 300
    /// Completed periods needed before any verdict is offered.
    static let minimumPeriods = 2
    static let cancelPercent: Double = 10
    static let downgradePercent: Double = 40
    static let upgradePercent: Double = 95
    /// Preference order for the window a subscription is judged on.
    static let billingLabels = ["week", "opus", "~day", "5h"]

    init() {}

    /// Keyed the way the Python cache already stores it, so imported data lands
    /// in the same buckets.
    static func key(provider: ProviderID, label: String) -> String {
        "\(provider.displayName):\(label)"
    }

    // MARK: - Recording

    func updatePeriods(_ periods: inout [String: PeriodTracker],
                       provider: ProviderID, window: UsageWindow) {
        let key = Self.key(provider: provider, label: window.label)
        var entry = periods[key] ?? PeriodTracker(currentEnd: window.resetsAt)
        let previousEnd = entry.currentEnd

        if let resetsAt = window.resetsAt, let previousEnd,
           resetsAt.timeIntervalSince(previousEnd) > Self.periodMatch {
            entry.done.append(CompletedPeriod(end: previousEnd, peak: entry.currentPeak))
            if entry.done.count > Self.periodCap {
                entry.done.removeFirst(entry.done.count - Self.periodCap)
            }
            entry.currentPeak = window.usedPercent
            entry.currentEnd = resetsAt
            periods[key] = entry
            return
        }

        entry.currentPeak = max(entry.currentPeak, window.usedPercent)
        // Hold the first-seen period end under sub-threshold jitter, so rolled
        // over history records the original boundary rather than a drifted one.
        if window.resetsAt != nil, previousEnd == nil {
            entry.currentEnd = window.resetsAt
        }
        periods[key] = entry
    }

    func updatePeriods(_ periods: inout [String: PeriodTracker],
                       snapshot: UsageSnapshot) {
        guard snapshot.hasUsableUsage else { return }
        for window in snapshot.windows {
            updatePeriods(&periods, provider: snapshot.provider, window: window)
        }
    }

    // MARK: - Judging

    func verdict(peaks: [Double]) -> SubscriptionVerdict {
        guard peaks.count >= Self.minimumPeriods, let top = peaks.max() else {
            return .unknown
        }
        if top >= Self.upgradePercent { return .upgrade }
        if top < Self.cancelPercent { return .cancel }
        if top < Self.downgradePercent { return .downgrade }
        return .keep
    }

    /// One row per provider, judged on its billing-relevant window.
    func rows(periods: [String: PeriodTracker],
              plans: [ProviderID: SubscriptionPlan]) -> [SubscriptionRow] {
        var byProvider: [ProviderID: [String: PeriodTracker]] = [:]
        for (key, entry) in periods {
            let parts = key.split(separator: ":", maxSplits: 1)
            guard parts.count == 2,
                  let provider = ProviderID(caseInsensitive: String(parts[0]))
            else { continue }
            byProvider[provider, default: [:]][String(parts[1])] = entry
        }

        return byProvider.keys
            .sorted { $0.displayName < $1.displayName }
            .compactMap { provider -> SubscriptionRow? in
                guard let labels = byProvider[provider],
                      let label = Self.billingLabels.first(where: { labels[$0] != nil })
                        ?? labels.keys.sorted().first,
                      let entry = labels[label]
                else { return nil }

                let peaks = entry.done.map(\.peak)
                let plan = plans[provider]
                let verdict = verdict(peaks: peaks)
                return SubscriptionRow(
                    provider: provider,
                    label: label,
                    periods: peaks.count,
                    peak: peaks.max(),
                    average: peaks.isEmpty
                        ? nil
                        : peaks.reduce(0, +) / Double(peaks.count),
                    verdict: verdict,
                    plan: plan?.name,
                    monthlyCost: plan?.monthlyCost,
                    currency: plan?.currency,
                    // Only a cancellation has a saving we can state without
                    // inventing a price for a cheaper plan.
                    saving: verdict == .cancel ? plan?.monthlyCost : nil
                )
            }
    }
}
