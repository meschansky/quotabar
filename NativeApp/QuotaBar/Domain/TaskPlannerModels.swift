import Foundation

/// Numbers the planner is allowed to reason with, in one place so their
/// boundaries can be tested rather than rediscovered.
enum TaskPlanLimits {
    /// Beyond a day the measured rate stops being a defensible assumption.
    static let maximumDuration: TimeInterval = 24 * 3_600
    static let maximumStartOffset: TimeInterval = 24 * 3_600
    static let parallelSessions = 1...4
    /// Finishing with less of the window than this is "tight", not "fits".
    static let tightRemainingPercent: Double = 15
    /// …as is finishing with less further working time than this.
    static let tightBufferMinutes: Double = 30
    /// A reset must land inside this horizon to be offered as "start later".
    static let waitHorizon: TimeInterval = 24 * 3_600
}

/// When the simulated task begins.
enum TaskPlanStart: Equatable, Sendable {
    case now
    case afterNextReset
    case at(Date)
}

struct TaskPlanRequest: Equatable, Sendable {
    let duration: TimeInterval
    let deadline: Date?
    let preferredProvider: ProviderID?
    let parallelSessions: Int
    let start: TaskPlanStart

    init(duration: TimeInterval,
         deadline: Date? = nil,
         preferredProvider: ProviderID? = nil,
         parallelSessions: Int = 1,
         start: TaskPlanStart = .now) {
        self.duration = duration
        self.deadline = deadline
        self.preferredProvider = preferredProvider
        self.parallelSessions = parallelSessions
        self.start = start
    }
}

enum TaskPlanRequestError: Equatable, Sendable {
    case durationNotPositive
    case durationTooLong
    case deadlineInPast
    case deadlineBeforeStart
    case parallelSessionsOutOfRange
    case startTooFarAhead
    case noProvidersAvailable
}

enum TaskFitVerdict: Equatable, Sendable {
    case fits
    case tight
    case doesNotFit
    case unknown
}

enum TaskFitReason: Equatable, Sendable {
    case exhaustsBeforeFinish(shortfallSeconds: TimeInterval)
    case exhaustsBeforeReset
    case missesDeadline(bySeconds: TimeInterval)
    case rateNotMeasured
    case quotaApproximate
    case noUsableUsage
}

/// How much of a projection is this user's own measured behaviour.
enum RateProvenance: Equatable, Sendable {
    case measured
    case estimated
    case unknown
}

/// One provider's answer to "can I finish this?", carrying everything the view
/// needs so no planning arithmetic happens during rendering.
struct ProviderTaskResult: Equatable, Identifiable, Sendable {
    let provider: ProviderID
    let verdict: TaskFitVerdict
    let expectedFinish: Date
    let requestedDuration: TimeInterval
    /// Hours of this task's pace the tightest window still holds.
    let usableCapacityHours: Double?
    /// Percentage of the limiting window left when the task ends.
    let expectedRemainingPercent: Double?
    /// The limiting window's usage right now, so a scenario can be drawn from
    /// where the user actually stands rather than from zero.
    let currentPercent: Double?
    let limitingWindowLabel: String?
    let crossesReset: Bool
    /// When the reset lands inside the task, so the bar can mark it.
    let resetAt: Date?
    let rateProvenance: RateProvenance
    let quotaApproximate: Bool
    let isStale: Bool
    let reason: TaskFitReason?
    let explanation: String
    /// Further working time left at the finish, at the simulated pace.
    let bufferSeconds: TimeInterval?
    /// When starting later would turn this into a fit.
    let suggestedStart: Date?

    var id: ProviderID { provider }

    /// Only a measured, non-inferred provider may be stated definitively.
    var isTrustworthy: Bool {
        rateProvenance == .measured && !quotaApproximate
    }
}

struct WaitSuggestion: Equatable, Sendable {
    let provider: ProviderID
    let start: Date
    let additionalCapacityHours: Double?
}

struct TaskPlan: Equatable, Sendable {
    let request: TaskPlanRequest
    let resolvedStart: Date
    let generatedAt: Date
    let errors: [TaskPlanRequestError]
    /// Nil when nothing measured and non-inferred can finish the task.
    let recommended: ProviderTaskResult?
    let alternatives: [ProviderTaskResult]
    let fallback: ProviderTaskResult?
    let waitSuggestion: WaitSuggestion?
    let isLearning: Bool
    /// One sentence naming what is measured and what stood in for it.
    let evidenceNote: String?
    /// One line per modelling choice this plan actually relied on.
    let assumptions: [String]

    static func rejected(_ request: TaskPlanRequest,
                         errors: [TaskPlanRequestError],
                         start: Date,
                         now: Date) -> TaskPlan {
        TaskPlan(request: request, resolvedStart: start, generatedAt: now,
                 errors: errors, recommended: nil, alternatives: [],
                 fallback: nil, waitSuggestion: nil, isLearning: false,
                 evidenceNote: nil, assumptions: [])
    }
}
