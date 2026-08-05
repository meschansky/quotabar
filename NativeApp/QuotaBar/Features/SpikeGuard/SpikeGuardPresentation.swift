import Foundation

/// Everything the Spike Guard card renders, derived without SwiftUI.
///
/// The view draws these values and nothing else — it performs no statistics, no
/// rounding, and no recommendation selection. Two rules hold everywhere in this
/// file:
///
/// - No project row ever carries a percentage. The evidence behind a project is
///   a count of live local sessions, which cannot support a share of the quota,
///   so a row says `likely` or `possible` and never a number.
/// - Project names are transient. They arrive from the current evidence batch,
///   are drawn, and are gone; nothing here writes, exports, or copies one, and
///   the combined accessibility label counts them rather than reading them out.
struct SpikeGuardPresentation: Equatable, Sendable {

    enum State: Equatable, Sendable {
        /// Nothing to say: no assessment, an ordinary burn, or out of scope.
        case hidden
        /// Not enough of the user's own history to call anything a spike yet.
        case warmingUp
        /// An anomalous reading that has not sustained long enough to be an event.
        case watching
        /// A sustained spike, with actions.
        case active
        /// A spike that has fallen back but is not closed yet.
        case cooldown
        /// This window could not be judged on the latest refresh.
        case unavailable
    }

    /// One live local project that may be behind the burn. No percentage, ever.
    struct ProjectRow: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        /// "2 sessions" — a count of live sessions, not a share of anything.
        let sessionText: String
        /// "likely major contributor · Build & edit · active 1 minute ago".
        let detail: String
    }

    let state: State
    let title: String
    let eyebrow: String?
    let summary: String
    /// "12% in 9 minutes".
    let impactText: String?
    /// "3.8x your usual pace".
    let rateText: String?
    /// "On pace for 92% in 30 minutes".
    let projectionText: String?
    let recommendation: String?
    let projects: [ProjectRow]
    let alertsDisabledNotice: String?
    /// The exact text the Copy guidance action puts on the clipboard, so the
    /// card and the clipboard can never disagree. Nil when there is no
    /// alternative provider to send work to.
    let copyGuidanceText: String?
    let accessibilityLabel: String

    static let expectedActionTitle = "Expected"
    static let remindActionTitle = "Remind me in 10 minutes"
    static let silenceActionTitle = "Silence until reset"
    static let copyActionTitle = "Copy guidance"

    static func make(assessment: SpikeGuardAssessment?,
                     contributors: [SpikeContributor],
                     globalAlertsEnabled: Bool,
                     now: Date) -> Self {
        guard let assessment, let state = state(for: assessment.phase) else {
            return hidden
        }

        let provider = assessment.key.provider
        let numbers = state == .active || state == .cooldown || state == .watching
        let impact = numbers ? impactText(assessment) : nil
        let rate = numbers ? rateText(assessment) : nil
        let projection = numbers ? projectionText(assessment) : nil
        let advice = state == .active || state == .cooldown
            ? recommendationText(assessment, provider: provider) : nil
        let rows = showsProjects(state)
            ? contributors.map { row(for: $0, now: now) } : []
        let summary = summary(state: state, provider: provider,
                              impact: impact, rate: rate)

        return Self(
            state: state,
            title: title(state: state, provider: provider),
            eyebrow: "Current \(UsageWindow.spokenName(for: assessment.key.label))",
            summary: summary, impactText: impact, rateText: rate,
            projectionText: projection, recommendation: advice, projects: rows,
            alertsDisabledNotice: state == .active && !globalAlertsEnabled
                ? "Alerts are off, so QuotaBar will not notify you about this."
                : nil,
            copyGuidanceText: assessment.recommendation?.alternative.map {
                copyGuidance(from: provider, to: $0.provider)
            },
            accessibilityLabel: accessibilityLabel(
                title: title(state: state, provider: provider), summary: summary,
                projection: projection, advice: advice, projectCount: rows.count))
    }

    /// The clipboard wording, shared with `SpikeGuardActionService` so the two
    /// cannot drift. Aggregate only: a provider to pause, a provider to
    /// continue in, and nothing about what was running.
    static func copyGuidance(from provider: ProviderID,
                             to alternative: ProviderID) -> String {
        "Pause new \(provider.displayName) work and continue in "
            + "\(alternative.displayName); QuotaBar shows safer capacity there."
    }

    static let hidden = Self(
        state: .hidden, title: "Spike guard", eyebrow: nil,
        summary: "Burn rate is normal for you.", impactText: nil, rateText: nil,
        projectionText: nil, recommendation: nil, projects: [],
        alertsDisabledNotice: nil, copyGuidanceText: nil,
        accessibilityLabel: "Spike guard. Burn rate is normal for you.")

    // MARK: - State

    private static func state(for phase: SpikeGuardPhase) -> State? {
        switch phase {
        case .disabled, .normal: nil
        case .warmingUp: .warmingUp
        case .watching: .watching
        case .active: .active
        case .cooldown: .cooldown
        case .unavailable: .unavailable
        }
    }

    /// Naming projects only makes sense while something is actually happening —
    /// the same rule the coordinator applies before publishing contributors.
    private static func showsProjects(_ state: State) -> Bool {
        switch state {
        case .watching, .active, .cooldown: true
        case .hidden, .warmingUp, .unavailable: false
        }
    }

    // MARK: - Copy

    private static func title(state: State, provider: ProviderID) -> String {
        let name = provider.displayName
        switch state {
        case .active: return "\(name) usage spike"
        case .cooldown: return "\(name) spike is easing"
        case .watching: return "Watching \(name)'s burn rate"
        case .warmingUp: return "Learning your normal \(name) pace"
        case .unavailable: return "\(name) spike check unavailable"
        case .hidden: return "Spike guard"
        }
    }

    private static func summary(state: State, provider: ProviderID,
                               impact: String?, rate: String?) -> String {
        let name = provider.displayName
        switch state {
        case .active:
            let measured = [impact, rate].compactMap { $0 }
            guard !measured.isEmpty else {
                return "\(name) is burning quota far faster than your usual pace."
            }
            return measured.joined(separator: " — ") + "."
        case .cooldown:
            return "The burn rate is falling back toward your usual pace. "
                + "QuotaBar will close this out if it holds."
        case .watching:
            let lead = [impact, rate].compactMap { $0 }.joined(separator: " — ")
            let tail = "QuotaBar waits five minutes before calling it a spike."
            return lead.isEmpty ? tail : lead + ". " + tail
        case .warmingUp:
            return "A spike is measured against your own history, and there is "
                + "not enough of it yet for this window."
        case .unavailable:
            return "QuotaBar could not read enough to judge this window on the "
                + "last refresh. Nothing is wrong with your quota."
        case .hidden:
            return "Burn rate is normal for you."
        }
    }

    private static func impactText(_ assessment: SpikeGuardAssessment) -> String? {
        guard let consumed = assessment.consumedPercent,
              let span = assessment.observedSpan else { return nil }
        return "\(percent(consumed))% in \(UsageCoordinator.proseDuration(span))"
    }

    private static func rateText(_ assessment: SpikeGuardAssessment) -> String? {
        assessment.multiplier.map { "\(multiple($0))x your usual pace" }
    }

    private static func projectionText(_ assessment: SpikeGuardAssessment)
        -> String? {
        assessment.projectedPercentIn30Minutes.map {
            "On pace for \(percent($0))% in 30 minutes"
        }
    }

    /// Where to go instead, and whether the parallel sessions are worth a look.
    /// Never an instruction to stop a CLI: QuotaBar does not touch them.
    private static func recommendationText(_ assessment: SpikeGuardAssessment,
                                          provider: ProviderID) -> String? {
        var parts: [String] = []
        if let alternative = assessment.recommendation?.alternative {
            let hours = MenuBarPresentation.Recommendation
                .hours(alternative.capacityHours)
            let disclosure = alternative.estimated ? " (est.)" : ""
            parts.append("\(alternative.provider.displayName) has ≈\(hours) "
                         + "available\(disclosure) — new work can go there")
        }
        if assessment.recommendation?.shouldReviewParallelWork == true {
            parts.append("More than one local session is running, so pausing one "
                         + "may be enough")
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: ". ") + "."
    }

    private static func row(for contributor: SpikeContributor,
                           now: Date) -> ProjectRow {
        let sessions = contributor.sessionCount
        let idle = UsageCoordinator.proseDuration(
            max(0, now.timeIntervalSince(contributor.lastActivityAt)))
        let detail = [
            contributor.likelihood.rawValue,
            ActivityBreakdownPresentation.displayName(for: contributor.category),
            "active \(idle) ago",
        ].joined(separator: " · ")
        return ProjectRow(
            id: contributor.id, name: contributor.projectName,
            sessionText: "\(sessions) session\(sessions == 1 ? "" : "s")",
            detail: detail)
    }

    /// One spoken sentence for the whole card. It counts projects instead of
    /// naming them: a screen reader should not read a project list aloud
    /// because a summary decided to.
    private static func accessibilityLabel(title: String, summary: String,
                                          projection: String?, advice: String?,
                                          projectCount: Int) -> String {
        var parts = [title, summary]
        if let projection { parts.append(projection + ".") }
        if let advice { parts.append(advice) }
        if projectCount > 0 {
            parts.append("\(projectCount) local "
                         + "project\(projectCount == 1 ? "" : "s") may be "
                         + "contributing.")
        }
        return parts.joined(separator: " ")
    }

    private static func percent(_ value: Double) -> Int {
        Int(Statistics.roundHalfToEven(max(0, value)))
    }

    /// "6x", not "6.0x"; "3.8x", not "4x".
    private static func multiple(_ value: Double) -> String {
        let tenths = (value * 10).rounded()
        guard tenths.truncatingRemainder(dividingBy: 10) != 0 else {
            return "\(Int(tenths / 10))"
        }
        return String(format: "%.1f", tenths / 10)
    }
}
