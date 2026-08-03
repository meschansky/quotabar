import Foundation

/// Percentages at which the app speaks up. Consumed by the alerting policy and
/// the switch hint; kept here beside the forecast they are derived from.
enum UsageThresholds {
    /// Notify once when a window crosses this.
    static let warningPercent: Double = 90
    /// …and re-arm only after it drops back below this, so wobble at the line
    /// cannot re-fire the alert.
    static let rearmPercent: Double = 85
    /// "This provider is nearly out."
    static let switchHotPercent: Double = 85
    /// "…that one still has room."
    static let switchCoolPercent: Double = 40
    /// Reset times jitter between fetches; two within this many seconds are the
    /// same billing period.
    static let resetMatch: TimeInterval = 300
}

/// Turns a window's sample history into a burn rate and a verdict on whether it
/// survives to its reset.
struct ForecastEngine: Sendable {

    /// How far back to measure a slope, per window. A five-hour window that
    /// resets soon needs a much shorter memory than a weekly one.
    static let lookbackByLabel: [String: TimeInterval] = [
        "5h": 90 * 60, "week": 24 * 3600, "opus": 24 * 3600,
    ]
    static let defaultLookback: TimeInterval = 6 * 3600
    /// A slope measured over less than this is noise.
    static let minimumSpan: TimeInterval = 15 * 60
    /// Slack either side of the reset within which the state is merely tight.
    static let tightMargin: TimeInterval = 30 * 60
    /// A usage drop bigger than this means the period reset.
    static let resetDrop: Double = 5
    /// …as does a reset time advancing by more than this.
    static let resetAdvance: TimeInterval = 60
    /// Below this a window is not meaningfully burning at all.
    static let idleRate: Double = 0.05

    init() {}

    /// The samples after the most recent reset — a drop of more than five
    /// points, or the reset time moving on.
    func samplesSinceReset(_ samples: [ActivitySample]) -> [ActivitySample] {
        guard samples.count > 1 else { return samples }
        var start = 0
        for index in 1..<samples.count {
            let previous = samples[index - 1], current = samples[index]
            let dropped = current.usedPercent < previous.usedPercent - Self.resetDrop
            var rolled = false
            if let before = previous.resetsAt, let after = current.resetsAt {
                rolled = after.timeIntervalSince(before) > Self.resetAdvance
            }
            if dropped || rolled { start = index }
        }
        return Array(samples[start...])
    }

    /// Percent of the window consumed per hour since the last reset, or nil
    /// when there is not yet enough to measure.
    func burnRate(samples: [ActivitySample], now: Date, label: String) -> Double? {
        let segment = samplesSinceReset(samples.sorted { $0.timestamp < $1.timestamp })
        guard segment.count >= 2 else { return nil }

        let lookback = Self.lookbackByLabel[label] ?? Self.defaultLookback
        let cutoff = now.addingTimeInterval(-lookback)
        var recent = segment.filter { $0.timestamp >= cutoff }
        if recent.count < 2 { recent = Array(segment.suffix(2)) }

        guard let low = recent.first, let high = recent.last else { return nil }
        let span = high.timestamp.timeIntervalSince(low.timestamp)
        // Too short to be a slope; this also covers a clock that jumped backwards.
        guard span >= Self.minimumSpan else { return nil }
        return max((high.usedPercent - low.usedPercent) / (span / 3600), 0)
    }

    /// `margin` is the seconds of slack between running empty and the reset.
    ///
    /// The previous state is deliberately sticky: without it a window sitting on
    /// the boundary would flip between states every refresh.
    func classify(margin: TimeInterval?, previousState: ForecastState?) -> ForecastState {
        guard let margin else { return .gathering }
        switch previousState {
        case .unsafe:
            return margin <= Self.tightMargin ? .unsafe : .tight
        case .safe:
            return margin >= -Self.tightMargin ? .safe : .tight
        default:
            if margin > Self.tightMargin { return .safe }
            if margin < -Self.tightMargin { return .unsafe }
            return .tight
        }
    }

    func forecast(window: UsageWindow, samples: [ActivitySample], now: Date,
                  previousState: ForecastState? = nil) -> UsageForecast {
        let rate = burnRate(samples: samples, now: now, label: window.label)
        guard let rate else {
            return UsageForecast(label: window.label, usedPercent: window.usedPercent,
                                 rate: nil, resetsAt: window.resetsAt,
                                 state: .gathering, emptyIn: nil, resetIn: nil,
                                 sparePercent: nil, leadTime: nil, safeRate: nil)
        }

        let emptyIn: TimeInterval? = rate > 0
            ? (100 - window.usedPercent) / rate * 3600
            : nil

        // Without a reset time there is nothing to run out *before*, so such a
        // window can never be unsafe.
        guard let resetsAt = window.resetsAt else {
            return UsageForecast(label: window.label, usedPercent: window.usedPercent,
                                 rate: rate, resetsAt: nil,
                                 state: rate < Self.idleRate ? .safe : .tight,
                                 emptyIn: emptyIn, resetIn: nil, sparePercent: nil,
                                 leadTime: nil, safeRate: nil)
        }

        let resetIn = resetsAt.timeIntervalSince(now)
        let safeRate = resetIn > 0 ? (100 - window.usedPercent) / (resetIn / 3600) : nil
        let state = classify(margin: (emptyIn ?? .infinity) - resetIn,
                             previousState: previousState)

        var sparePercent: Double?
        var leadTime: TimeInterval?
        switch state {
        case .safe:
            sparePercent = max(0, 100 - window.usedPercent
                                  - rate * max(resetIn, 0) / 3600)
        case .unsafe:
            if let emptyIn {
                let lead = resetIn - emptyIn
                leadTime = lead > 0 ? lead : nil
            }
        case .tight, .gathering:
            break
        }

        return UsageForecast(label: window.label, usedPercent: window.usedPercent,
                             rate: rate, resetsAt: resetsAt, state: state,
                             emptyIn: emptyIn, resetIn: resetIn,
                             sparePercent: sparePercent, leadTime: leadTime,
                             safeRate: safeRate)
    }
}
