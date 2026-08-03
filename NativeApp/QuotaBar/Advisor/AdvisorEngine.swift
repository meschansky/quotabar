import Foundation

extension Dictionary where Key == String, Value == Optional<Double> {
    /// Flattens the double optional a `[String: Double?]` lookup produces.
    ///
    /// Never write `dictionary[label] ?? nil ?? fallback`: `??` promotes the
    /// left side to `Double??`, so a measured-but-nil entry reads as non-nil
    /// and the fallback is silently skipped.
    func rate(for label: String) -> Double? { self[label] ?? nil }

    /// Stores a rate that may be nil. Plain subscript assignment of a nil
    /// `Double?` would delete the key instead of recording "not measured".
    mutating func setRate(_ rate: Double?, for label: String) {
        updateValue(rate, forKey: label)
    }
}

/// A provider's remaining capacity, plus how much to trust the figure.
struct ProviderCapacity: Equatable, Sendable {
    /// Hours of the user's typical work left, or nil when unknowable.
    let capacityHours: Double?
    /// The provider's own percentages are inferred (Gemini).
    let approximate: Bool
    /// This user's rate for the provider is unmeasured, so a general rate stood in.
    let estimated: Bool
}

/// Learns how fast this user burns quota while actually working and how long
/// their sessions run, then answers "which provider now" and "can I finish this".
struct AdvisorEngine: Sendable {

    /// Below this the user was idle, not working.
    static let activeRate: Double = 0.5
    /// Active intervals needed before a rate is trusted.
    static let minimumIntervals = 8
    /// A longer quiet gap starts a new session.
    static let sessionGap: TimeInterval = 30 * 60
    /// Longer spans are not attributable work — sleep, downtime, a closed lid.
    static let maximumInterval: TimeInterval = sessionGap
    /// Sessions needed before task sizes are trusted.
    static let minimumSessions = 5

    private let subscriptionEngine: SubscriptionEngine

    init(subscriptionEngine: SubscriptionEngine = SubscriptionEngine()) {
        self.subscriptionEngine = subscriptionEngine
    }

    /// One stretch of consecutive samples during which usage rose.
    struct ActiveInterval: Equatable, Sendable {
        let end: Date
        let hours: Double
        let rate: Double
    }

    // MARK: - Learning

    func activeIntervals(_ samples: [ActivitySample]) -> [ActiveInterval] {
        let rows = samples.sorted { $0.timestamp < $1.timestamp }
        var out: [ActiveInterval] = []
        for (previous, current) in zip(rows, rows.dropFirst()) {
            let seconds = current.timestamp.timeIntervalSince(previous.timestamp)
            let delta = current.usedPercent - previous.usedPercent
            guard seconds > 0, delta > 0, seconds <= Self.maximumInterval else { continue }
            let hours = seconds / 3600
            let rate = delta / hours
            if rate >= Self.activeRate {
                out.append(ActiveInterval(end: current.timestamp, hours: hours, rate: rate))
            }
        }
        return out
    }

    /// Median percent-per-hour while actually working, or nil when not yet knowable.
    func typicalRate(samples: [ActivitySample]) -> Double? {
        let rates = activeIntervals(samples).map(\.rate)
        guard rates.count >= Self.minimumIntervals else { return nil }
        return Statistics.median(rates)
    }

    /// The user's median working rate across every window measured so far.
    func overallRate(_ rates: [ProviderID: [String: Double?]]) -> Double? {
        Statistics.median(rates.values.flatMap { $0.values.compactMap { $0 } })
    }

    /// Durations in hours of each work session; a long quiet gap splits them.
    func sessions(_ samples: [ActivitySample]) -> [Double] {
        let intervals = activeIntervals(samples)
        guard let first = intervals.first else { return [] }

        var durations: [Double] = []
        var start = first.end.timeIntervalSince1970 - first.hours * 3600
        var last = first.end.timeIntervalSince1970

        for interval in intervals.dropFirst() {
            let begin = interval.end.timeIntervalSince1970 - interval.hours * 3600
            if begin - last > Self.sessionGap {
                durations.append((last - start) / 3600)
                start = begin
            }
            last = interval.end.timeIntervalSince1970
        }
        durations.append((last - start) / 3600)
        return durations.filter { $0 > 0 }
    }

    /// Task lengths learned from session durations, or nil until there are enough.
    func taskSizes(sampleGroups: [[ActivitySample]]) -> [TaskSize: Double]? {
        let durations = sampleGroups.flatMap { sessions($0) }
        guard durations.count >= Self.minimumSessions else { return nil }
        return TaskSize.allCases.reduce(into: [:]) { result, size in
            result[size] = Statistics.percentile(durations, p: size.percentile)
        }
    }

    // MARK: - Capacity

    /// Hours of typical work left in this window, or nil when unknowable.
    func capacity(window: UsageWindow, rate: Double?) -> Double? {
        guard let rate, rate > 0 else { return nil }
        return max(0, 100 - window.usedPercent) / rate
    }

    /// A task fits if the quota covers it, or if the window refills before the
    /// user would run out.
    func windowReady(window: UsageWindow, rate: Double?, now: Date,
                     taskHours: Double) -> Readiness {
        guard let capacity = capacity(window: window, rate: rate) else { return .unknown }
        if capacity >= taskHours { return .ready }
        if let resetsAt = window.resetsAt,
           resetsAt.timeIntervalSince(now) / 3600 <= capacity { return .ready }
        return .notReady
    }

    /// Capacity of the tightest window, or nil when no window is knowable.
    func providerCapacity(windows: [UsageWindow],
                          rates: [String: Double?]) -> Double? {
        windows.compactMap { capacity(window: $0, rate: rates.rate(for: $0.label)) }.min()
    }

    /// Every window must allow the task; one unknowable window makes the whole
    /// verdict unknown rather than false.
    func readiness(windows: [UsageWindow], rates: [String: Double?], now: Date,
                   taskSizes: [TaskSize: Double]?) -> [TaskSize: Readiness] {
        guard let taskSizes, !windows.isEmpty else { return [:] }
        return taskSizes.reduce(into: [:]) { result, entry in
            let verdicts = windows.map {
                windowReady(window: $0, rate: rates.rate(for: $0.label), now: now,
                            taskHours: entry.value)
            }
            if verdicts.contains(.unknown) {
                result[entry.key] = .unknown
            } else {
                result[entry.key] = verdicts.allSatisfy { $0 == .ready } ? .ready : .notReady
            }
        }
    }

    /// Best capacity first. Providers with no knowable capacity drop out.
    func rank(_ capacities: [ProviderID: ProviderCapacity]) -> [RankedProvider] {
        capacities
            .compactMap { provider, capacity -> RankedProvider? in
                guard let hours = capacity.capacityHours else { return nil }
                return RankedProvider(provider: provider, capacityHours: hours,
                                      approximate: capacity.approximate,
                                      estimated: capacity.estimated)
            }
            .sorted { left, right in
                if left.capacityHours != right.capacityHours {
                    return left.capacityHours > right.capacityHours
                }
                // Dictionaries have no order of their own, so equal capacities
                // fall back to display order and the recommendation stays put
                // between refreshes.
                return Self.displayOrder(left.provider) < Self.displayOrder(right.provider)
            }
    }

    private static func displayOrder(_ provider: ProviderID) -> Int {
        ProviderID.allCases.firstIndex(of: provider) ?? .max
    }

    /// How the current pace compares with one that would last to the reset.
    func paceNote(_ forecast: UsageForecast) -> PaceNote? {
        guard let rate = forecast.rate,
              let safeRate = forecast.safeRate, safeRate != 0 else { return nil }
        let ratio = rate / safeRate
        if ratio > 1.1 {
            return .overSafePace(
                percentOver: Int(Statistics.roundHalfToEven((ratio - 1) * 100))
            )
        }
        if ratio < 0.9 { return .wellWithinPace }
        return .atSafePace
    }

    // MARK: - Everything at once

    /// Computed once per refresh and handed to the menu bar and dashboard.
    func summarize(snapshots: [UsageSnapshot],
                   forecasts: [ProviderID: [UsageForecast]],
                   history: [ActivitySample],
                   periods: [String: PeriodTracker],
                   plans: [ProviderID: SubscriptionPlan],
                   now: Date) -> AdvisorSummary {
        let live = snapshots.filter(\.hasUsableUsage)

        var rates: [ProviderID: [String: Double?]] = [:]
        for snapshot in live {
            for window in snapshot.windows {
                let samples = history.filter {
                    $0.provider == snapshot.provider && $0.label == window.label
                }
                rates[snapshot.provider, default: [:]]
                    .setRate(typicalRate(samples: samples), for: window.label)
            }
        }

        // Task sizes come from *all* history, not just the providers reporting
        // right now — a logged-out CLI must not erase what it taught us.
        var byWindow: [String: [ActivitySample]] = [:]
        for sample in history {
            byWindow["\(sample.provider.rawValue):\(sample.label)", default: []]
                .append(sample)
        }
        let sizes = taskSizes(sampleGroups: Array(byWindow.values))

        let fallbackRate = overallRate(rates)
        var capacities: [ProviderID: ProviderCapacity] = [:]
        var readinessByProvider: [ProviderID: [TaskSize: Readiness]] = [:]
        for snapshot in live {
            let measured = rates[snapshot.provider] ?? [:]
            // An unmeasured provider is a candidate, not a disqualification: use
            // how fast this user works generally and disclose the estimate.
            var effective: [String: Double?] = [:]
            for window in snapshot.windows {
                var rate = measured.rate(for: window.label)
                if rate == nil { rate = fallbackRate }
                effective.setRate(rate, for: window.label)
            }
            capacities[snapshot.provider] = ProviderCapacity(
                capacityHours: providerCapacity(windows: snapshot.windows,
                                                rates: effective),
                approximate: snapshot.windows.contains(where: \.approximate),
                estimated: snapshot.windows.contains { measured.rate(for: $0.label) == nil }
            )
            readinessByProvider[snapshot.provider] = readiness(
                windows: snapshot.windows, rates: effective, now: now, taskSizes: sizes
            )
        }

        var pace: [ProviderID: PaceNote] = [:]
        for (provider, windowForecasts) in forecasts {
            if let note = windowForecasts.compactMap({ paceNote($0) }).first {
                pace[provider] = note
            }
        }

        return AdvisorSummary(
            rates: rates,
            taskSizes: sizes,
            ranked: rank(capacities),
            readiness: readinessByProvider,
            pace: pace,
            subscriptions: subscriptionEngine.rows(periods: periods, plans: plans)
        )
    }
}
