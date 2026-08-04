import Foundation

/// How much AI-assisted work the user means to get through today.
///
/// Dated so it expires on its own: a goal is about one day, and a stale one
/// silently applied to the next would be a number the user never chose.
struct DailyWorkGoal: Codable, Equatable, Sendable {
    let localDateKey: String
    let targetHours: Double

    enum CodingKeys: String, CodingKey {
        case localDateKey = "date"
        case targetHours = "hours"
    }
}

enum DailyGoalLimits {
    static let range: ClosedRange<Double> = 0.5...16
    /// Used only when nothing has been learned and nothing chosen.
    static let fallbackHours: Double = 2
}

/// Where today's target came from, so the card can say which it is.
enum DailyGoalSource: Equatable, Sendable {
    case user
    case learned
    case fallback
}

/// One block of the day's work, assigned to a provider that can back it.
struct DailyPlanAllocation: Equatable, Identifiable, Sendable {
    let provider: ProviderID
    let hours: Double
    /// Set when this block only becomes available after a reset.
    let startsAfterReset: Date?
    let provenance: RateProvenance
    /// Why this provider, in one clause.
    let reason: String

    var id: ProviderID { provider }
}

struct DailyPlanReset: Equatable, Identifiable, Sendable {
    let id: String
    let provider: ProviderID
    let windowLabel: String
    let at: Date
}

/// An allocation of today's remaining capacity — deliberately not a schedule.
/// There is no calendar here, and none is implied.
struct DailyPlan: Equatable, Sendable {
    let targetHours: Double
    let targetSource: DailyGoalSource
    let recommendedNow: ProviderID?
    let allocations: [DailyPlanAllocation]
    /// Hours backed by measured, non-inferred capacity.
    let coveredHours: Double
    let unmetHours: Double
    /// Capacity that exists but rests on a borrowed pace, reported apart from
    /// the confirmed total rather than folded into it.
    let estimatedOnlyHours: Double
    let upcomingResets: [DailyPlanReset]
    let atRiskProviders: [ProviderID]
    let isLearning: Bool
    let explanation: [String]
}
