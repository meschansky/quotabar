import Foundation

/// Identifies one reset period of one window — the unit Spike Guard reasons
/// about. Two samples belong to the same window only when all three match.
struct SpikeWindowKey: Codable, Equatable, Hashable, Sendable {
    let provider: ProviderID
    let label: String
    let resetsAt: Date?
}

/// How far into its window a moment sits, coarsened to three buckets so a
/// personal baseline can be phase-specific without needing a huge sample.
enum SpikeResetPhase: String, Codable, CaseIterable, Sendable {
    case early, middle, late
}

/// A user's typical burn rate for one provider/label/phase, built from their
/// own history — never a fixed number applied to everyone.
struct SpikeBaseline: Equatable, Sendable {
    let medianRate: Double
    let p90Rate: Double
    let observationCount: Int
    let activeDayCount: Int
    let phase: SpikeResetPhase
}

/// One measured burn — either a historical rate contributing to a baseline,
/// or the in-progress rate being checked against one.
struct SpikeObservation: Equatable, Sendable {
    let startedAt: Date
    let endedAt: Date
    let rate: Double
    let consumedPercent: Double
    let sampleCount: Int
}

/// The tunable thresholds Spike Guard's engines share. Values are fixed
/// constants rather than settings — the feature's whole premise is a stable,
/// predictable trigger, not one the user has to tune.
enum SpikeGuardLimits {
    static let historyRetention: TimeInterval = HistoryStore.retention
    static let minimumBaselineObservations = 8
    static let minimumBaselineDays = 2
    static let minimumInterval: TimeInterval = 60
    static let maximumInterval: TimeInterval = 30 * 60
    static let minimumCurrentSpan: TimeInterval = 5 * 60
    static let maximumCurrentSpan: TimeInterval = 30 * 60
    static let minimumCurrentSamples = 3
    static let minimumImpactPercent = 3.0
    static let multiplier = 2.5
    static let highNormalMultiplier = 1.25
    static let absoluteRateFloor = 0.5
    static let sustainDuration: TimeInterval = 5 * 60
    static let evidenceFreshness: TimeInterval = 10 * 60
    static let rearmMultiplier = 1.5
}
