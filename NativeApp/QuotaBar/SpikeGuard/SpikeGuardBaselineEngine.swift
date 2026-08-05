import Foundation

/// Turns raw activity samples into "how fast does this window normally
/// burn" so Spike Guard can tell an ordinary jump from an abnormal one.
///
/// Every method here is pure — given the same samples and reference time it
/// always returns the same answer — so the state machine that consumes this
/// (a later task) can call it on every refresh without side effects.
struct SpikeGuardBaselineEngine: Sendable {

    /// How far into its own window a moment sits, coarsened to the three
    /// phases the baseline buckets by. A window whose reset has already
    /// passed clamps to the very end of `.late`.
    func resetPhase(label: String, resetsAt: Date, at timestamp: Date) -> SpikeResetPhase {
        let duration = Self.nominalDuration(for: label)
        let fraction = min(max(resetsAt.timeIntervalSince(timestamp) / duration, 0), 1)
        if fraction > 2.0 / 3.0 { return .early }
        if fraction > 1.0 / 3.0 { return .middle }
        return .late
    }

    /// The user's typical burn rate for this provider/label/phase, or nil
    /// when there is not yet enough history to trust one.
    ///
    /// Requires at least `SpikeGuardLimits.minimumBaselineObservations` rate
    /// observations spread across at least `SpikeGuardLimits.minimumBaselineDays`
    /// distinct local calendar days — a single busy day should not read as
    /// an established personal baseline.
    func baseline(samples: [ActivitySample], provider: ProviderID, label: String,
                  phase: SpikeResetPhase, excludingAfter cutoff: Date,
                  calendar: Calendar = .current) -> SpikeBaseline? {
        let rates = rateObservations(samples: samples, provider: provider, label: label, phase: phase)
            .filter { $0.endedAt < cutoff }
        let days = Set(rates.map { SettingsStore.localDateKey($0.endedAt, calendar: calendar) })
        guard rates.count >= SpikeGuardLimits.minimumBaselineObservations,
              days.count >= SpikeGuardLimits.minimumBaselineDays else { return nil }
        let values = rates.map(\.rate)
        guard let median = Statistics.median(values),
              let p90 = Statistics.percentile(values, p: 90) else { return nil }
        return SpikeBaseline(medianRate: median, p90Rate: p90,
                             observationCount: values.count, activeDayCount: days.count,
                             phase: phase)
    }

    /// The in-progress burn across every sample of this window, or nil when
    /// there is not yet enough of it to speak to.
    ///
    /// A sample belongs to this window by `sameResetIdentity`, the same rule
    /// `rateObservations` applies to a pair, and deliberately not by `==`. A
    /// stored reset time cannot be compared exactly against a live one:
    /// `HistoryStore` keeps it as a Double epoch, and `Date`'s conversion
    /// between its own reference date and the epoch is not bit-exact in that
    /// direction, so roughly half of all real reset times return from storage
    /// a fraction of a microsecond from the value that went in — identical as
    /// instants, unequal as values. Matching exactly left most real windows
    /// silently unmeasured.
    ///
    /// `now` is not read here — it exists so the signature matches what the
    /// state machine that owns `SpikeGuardLimits.evidenceFreshness` needs to
    /// call and, unlike this pure engine, is expected to reason about
    /// staleness; this method itself performs no recency check of its own.
    func currentObservation(samples: [ActivitySample], key: SpikeWindowKey,
                            now: Date) -> SpikeObservation? {
        let matching = samples
            .filter { $0.provider == key.provider && $0.label == key.label
                && Self.sameResetIdentity($0.resetsAt, key.resetsAt) }
            .sorted { $0.timestamp < $1.timestamp }
        guard matching.count >= SpikeGuardLimits.minimumCurrentSamples,
              let first = matching.first, let last = matching.last else { return nil }

        let span = last.timestamp.timeIntervalSince(first.timestamp)
        guard span >= SpikeGuardLimits.minimumCurrentSpan,
              span <= SpikeGuardLimits.maximumCurrentSpan else { return nil }

        let delta = last.usedPercent - first.usedPercent
        guard delta.isFinite, delta >= SpikeGuardLimits.minimumImpactPercent else { return nil }

        return SpikeObservation(startedAt: first.timestamp, endedAt: last.timestamp,
                                rate: delta / (span / 3600), consumedPercent: delta,
                                sampleCount: matching.count)
    }

    /// One rate per eligible adjacent pair: same provider and label, a
    /// plausible interval apart, a positive finite delta that does not
    /// itself look like a reset, and landing in the requested phase.
    private func rateObservations(samples: [ActivitySample], provider: ProviderID,
                                  label: String, phase: SpikeResetPhase) -> [SpikeObservation] {
        let matching = samples
            .filter { $0.provider == provider && $0.label == label }
            .sorted { $0.timestamp < $1.timestamp }
        guard matching.count > 1 else { return [] }

        var results: [SpikeObservation] = []
        for index in 1..<matching.count {
            let previous = matching[index - 1]
            let current = matching[index]

            let interval = current.timestamp.timeIntervalSince(previous.timestamp)
            guard interval >= SpikeGuardLimits.minimumInterval,
                  interval <= SpikeGuardLimits.maximumInterval else { continue }

            let delta = current.usedPercent - previous.usedPercent
            // A reset boundary always shows up as usage dropping, so this
            // guard alone already satisfies "reject a drop greater than
            // ForecastEngine.resetDrop" — no separate drop check is reachable.
            guard delta.isFinite, delta > 0 else { continue }

            guard Self.sameResetIdentity(previous.resetsAt, current.resetsAt) else { continue }

            guard let resetsAt = current.resetsAt else { continue }
            guard resetPhase(label: label, resetsAt: resetsAt, at: current.timestamp) == phase
            else { continue }

            results.append(SpikeObservation(startedAt: previous.timestamp, endedAt: current.timestamp,
                                            rate: delta / (interval / 3600), consumedPercent: delta,
                                            sampleCount: 2))
        }
        return results
    }

    /// Whether two adjacent samples belong to the same reset period: both
    /// sides unknown, or both known and within `ForecastEngine.resetAdvance`
    /// of each other. A pair where only one side knows its reset time is
    /// exactly as suspect as one where the reset visibly jumped — either way
    /// it is not evidence of one continuous reset period.
    static func sameResetIdentity(_ previous: Date?, _ current: Date?) -> Bool {
        switch (previous, current) {
        case (nil, nil):
            true
        case let (before?, after?):
            abs(after.timeIntervalSince(before)) <= ForecastEngine.resetAdvance
        case (nil, _?), (_?, nil):
            false
        }
    }

    private static func nominalDuration(for label: String) -> TimeInterval {
        switch label {
        case "5h": 5 * 3600
        case "week", "opus": 7 * 86_400
        default: ForecastEngine.defaultLookback
        }
    }
}
