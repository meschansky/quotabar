import Foundation

/// How much completed-period evidence stands behind a verdict.
///
/// The ladder is aligned to `SubscriptionEngine.minimumPeriods`, not invented:
/// `.learning` covers exactly the range in which that engine offers no verdict
/// at all.
enum EvidenceConfidence: Equatable, Sendable {
    case learning
    case low
    case medium
    case high

    var label: String {
        switch self {
        case .learning: "Learning"
        case .low: "Low confidence"
        case .medium: "Medium confidence"
        case .high: "High confidence"
        }
    }
}

/// What the coach suggests. Deliberately calm: none of these is an instruction.
enum ValueAction: Equatable, Sendable {
    case keep
    case review
    case considerCancelling
    case needsData

    var chip: String {
        switch self {
        case .keep: "KEEP"
        case .review: "REVIEW"
        case .considerCancelling: "CONSIDER CANCELLING"
        case .needsData: "NEEDS DATA"
        }
    }

    var sentence: String {
        switch self {
        case .keep: "Usage supports keeping this plan"
        case .review: "Review before renewal"
        case .considerCancelling: "Consider cancelling"
        case .needsData: "Not enough evidence yet"
        }
    }
}

enum SubscriptionValueLimits {
    /// Cancellations below this confidence are shown but not banked into the
    /// recoverable total.
    static let bankableConfidence: [EvidenceConfidence] = [.medium, .high]
    static let lowConfidenceMax = 3
    static let mediumConfidenceMax = 7
}

struct SubscriptionValueAssessment: Equatable, Identifiable, Sendable {
    let provider: ProviderID
    let verdict: SubscriptionVerdict
    let confidence: EvidenceConfidence
    let completedPeriods: Int
    let averageUtilisation: Double?
    let peakUtilisation: Double?
    /// Consecutive quiet periods, newest first.
    let lowUsageStreak: Int
    let planName: String?
    let monthlyCost: Decimal?
    let currency: String?
    let renewalDate: Date?
    /// "renews in 12d", only when configured and still ahead.
    let renewalText: String?
    /// Stated for a cancellation only — the one verdict whose saving needs no
    /// guess about what a cheaper plan would cost.
    let monthlyRecoverable: Decimal?
    let potentialAnnualSaving: Decimal?
    let evidence: [String]
    let action: ValueAction
    /// What this assessment cannot conclude, and why.
    let limitation: String?

    var id: ProviderID { provider }
}

struct SubscriptionValueSummary: Equatable, Sendable {
    /// Nil when nothing is priced, or when prices disagree about currency.
    let totalMonthly: Decimal?
    let currency: String?
    let recoverableMonthly: Decimal?
    let potentialAnnual: Decimal?
    let learningCount: Int
    let assessments: [SubscriptionValueAssessment]
}
