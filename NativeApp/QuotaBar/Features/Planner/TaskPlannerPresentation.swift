import Foundation

/// Everything the Planner screen shows, derived without SwiftUI so the wording
/// — especially the disclosures — is testable without a running app.
struct TaskPlannerPresentation: Equatable, Sendable {

    struct Preset: Equatable, Identifiable, Sendable {
        let size: TaskSize
        let duration: TimeInterval
        let label: String
        /// "30m", "2h" — the duration this preset will actually plan.
        let detail: String

        var id: TaskSize { size }
    }

    struct Row: Equatable, Identifiable, Sendable {
        let provider: ProviderID
        let name: String
        let verdictChip: String
        let verdictTint: RGB
        let explanation: String
        /// "finishes 11:40", absent when nothing could be projected.
        let finishText: String?
        /// "34% left", or an em dash — never "0%" for an unread provider.
        let remainingText: String
        let limitingText: String?
        /// "estimated pace", "inferred quota", "stale reading".
        let disclosures: [String]
        let currentPercent: Double?
        let projectedPercent: Double?
        let threshold: Double
        /// Where the reset sits along the task, 0…1, for the scenario bar.
        let resetFraction: Double?
        let waitText: String?
        let accessibilityLabel: String

        var id: ProviderID { provider }
    }

    /// What the fallback presets are, when the user's own are not yet learned.
    static let fallbackPresets: [TaskSize: TimeInterval] = [
        .quickFix: 30 * 60, .feature: 2 * 3_600, .longRun: 4 * 3_600,
    ]

    let headline: String
    let subhead: String?
    let recommended: Row?
    let rows: [Row]
    let fallbackText: String?
    let waitText: String?
    let evidenceNote: String?
    let assumptions: [String]
    let errorMessages: [String]
    let isLearning: Bool
    let presets: [Preset]
    let presetsAreLearned: Bool
    let presetDisclosure: String?

    init(plan: TaskPlan?,
         advisor: AdvisorSummary,
         threshold: Double,
         now: Date,
         locale: Locale = .current,
         timeZone: TimeZone = .current) {

        let learned = advisor.taskSizes
        presetsAreLearned = learned != nil
        presetDisclosure = learned == nil
            ? "Typical durations, until QuotaBar has learned yours."
            : nil
        presets = TaskSize.allCases.map { size in
            let duration = learned?[size].map { $0 * 3_600 }
                ?? Self.fallbackPresets[size]
                ?? 3_600
            return Preset(size: size, duration: duration,
                          label: size.rawValue.prefix(1).uppercased()
                              + size.rawValue.dropFirst(),
                          detail: UsageCoordinator.shortDuration(duration))
        }

        guard let plan else {
            headline = "Plan a task"
            subhead = "Choose how long it will take and QuotaBar will say which "
                + "provider is projected to finish it."
            recommended = nil
            rows = []
            fallbackText = nil
            waitText = nil
            evidenceNote = nil
            assumptions = []
            errorMessages = []
            isLearning = learned == nil
            return
        }

        errorMessages = plan.errors.map(Self.message(for:))
        isLearning = plan.isLearning
        evidenceNote = plan.evidenceNote
        assumptions = plan.assumptions

        let ordered = [plan.recommended].compactMap { $0 } + plan.alternatives
        let built = ordered.map {
            Self.row($0, plan: plan, threshold: threshold,
                     locale: locale, timeZone: timeZone)
        }
        rows = built
        recommended = plan.recommended.flatMap { best in
            built.first { $0.provider == best.provider }
        }

        if !plan.errors.isEmpty {
            headline = "Check the task details"
            subhead = nil
        } else if plan.isLearning && plan.recommended == nil {
            headline = "QuotaBar is still learning your working pace."
            subhead = "It will recommend a provider once it has measured how "
                + "fast you work."
        } else if let best = plan.recommended {
            headline = "Use \(best.provider.displayName) for this task"
            subhead = best.explanation
        } else {
            headline = "No available provider is projected to finish this task."
            subhead = plan.waitSuggestion == nil
                ? "Try a shorter task, or fewer sessions at once."
                : nil
        }

        fallbackText = plan.fallback.map {
            "Fallback \($0.provider.displayName)"
        }
        waitText = plan.waitSuggestion.map {
            "Best after \(Self.clock($0.start, locale: locale, timeZone: timeZone))"
        }
    }

    // MARK: - Rows

    private static func row(_ result: ProviderTaskResult,
                            plan: TaskPlan,
                            threshold: Double,
                            locale: Locale,
                            timeZone: TimeZone) -> Row {
        var disclosures: [String] = []
        if result.rateProvenance == .estimated { disclosures.append("estimated pace") }
        if result.quotaApproximate { disclosures.append("inferred quota") }
        if result.isStale { disclosures.append("stale reading") }

        let remaining = result.expectedRemainingPercent.map {
            "\(Int(Statistics.roundHalfToEven($0)))% left"
        }
        let finishClock = clock(result.expectedFinish, locale: locale,
                                timeZone: timeZone)
        let finish = result.expectedRemainingPercent == nil
            ? nil
            : "finishes \(finishClock)"

        // Where the refill lands along the task, so the bar can mark it.
        var resetFraction: Double?
        if let resetAt = result.resetAt, result.requestedDuration > 0 {
            let start = result.expectedFinish
                .addingTimeInterval(-result.requestedDuration)
            let fraction = resetAt.timeIntervalSince(start) / result.requestedDuration
            resetFraction = (0...1).contains(fraction) ? fraction : nil
        }

        return Row(
            provider: result.provider,
            name: result.provider.displayName,
            verdictChip: chip(result.verdict),
            verdictTint: tint(result.verdict),
            explanation: result.explanation,
            finishText: finish,
            remainingText: remaining ?? "—",
            limitingText: result.limitingWindowLabel.map {
                "limited by the \(UsageWindow.spokenName(for: $0))"
            },
            disclosures: disclosures,
            currentPercent: result.currentPercent,
            projectedPercent: result.expectedRemainingPercent.map { 100 - $0 },
            threshold: threshold,
            resetFraction: resetFraction,
            waitText: result.suggestedStart.map {
                "Best after \(clock($0, locale: locale, timeZone: timeZone))"
            },
            accessibilityLabel: accessibilityLabel(result, finish: finish,
                                                   remaining: remaining))
    }

    private static func accessibilityLabel(_ result: ProviderTaskResult,
                                           finish: String?,
                                           remaining: String?) -> String {
        var parts = [result.provider.displayName,
                     chip(result.verdict).lowercased(),
                     UsageCoordinator.proseDuration(result.requestedDuration)]
        guard let finish, let remaining else {
            parts.append("no projection available")
            return parts.joined(separator: ", ") + "."
        }
        parts.append(finish)
        parts.append("about \(remaining.replacingOccurrences(of: " left", with: "")) remaining")
        parts.append(provenanceWord(result))
        if let label = result.limitingWindowLabel {
            parts.append("limited by the \(UsageWindow.spokenName(for: label))")
        }
        return parts.joined(separator: ", ") + "."
    }

    private static func provenanceWord(_ result: ProviderTaskResult) -> String {
        if result.quotaApproximate { return "inferred" }
        return switch result.rateProvenance {
        case .measured: "measured"
        case .estimated: "estimated"
        case .unknown: "unmeasured"
        }
    }

    private static func chip(_ verdict: TaskFitVerdict) -> String {
        switch verdict {
        case .fits: "Fits"
        case .tight: "Tight"
        case .doesNotFit: "Won't finish"
        case .unknown: "Unknown"
        }
    }

    private static func tint(_ verdict: TaskFitVerdict) -> RGB {
        switch verdict {
        case .fits: Palette.ok
        case .tight: Palette.watch
        case .doesNotFit: Palette.over
        case .unknown: Palette.tertiary
        }
    }

    private static func clock(_ date: Date,
                              locale: Locale,
                              timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = "H:mm"
        return formatter.string(from: date)
    }

    private static func message(for error: TaskPlanRequestError) -> String {
        switch error {
        case .durationNotPositive: "Enter how long the task will take."
        case .durationTooLong: "QuotaBar plans up to 24 hours ahead."
        case .deadlineInPast: "That deadline has already passed."
        case .deadlineBeforeStart: "That deadline is before the task would start."
        case .parallelSessionsOutOfRange: "Choose between 1 and 4 sessions."
        case .startTooFarAhead: "Choose a start within the next 24 hours."
        case .noProvidersAvailable: "No provider is reporting usage right now."
        }
    }
}
