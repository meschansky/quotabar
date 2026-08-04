import Foundation

/// Pure display copy for Continuity Mode. Never holds transcript text.
struct ContinuityPresentation: Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        case off
        case scanning
        case noRecentSession
        case ready
        case atRisk
        case preview
        case failed
    }

    let mode: Mode
    let headline: String
    let body: String
    let primaryButtonTitle: String
    let secondaryButtonTitle: String?
    let riskWarning: String?
    let targetDisclosure: String?
    let accessibilitySummary: String
    let relativeTime: String?
    let sessionLines: [SessionLine]
    let suggestionLine: String?

    struct SessionLine: Equatable, Identifiable, Sendable {
        let id: String
        let title: String
        let subtitle: String
    }

    // MARK: - Factory

    static func make(
        state: ContinuityState,
        draft: HandoffDraft?,
        preview: HandoffPack?,
        now: Date
    ) -> ContinuityPresentation {
        if draft != nil || preview != nil {
            return previewPresentation(preview: preview, now: now)
        }
        switch state {
        case .disabled:
            return ContinuityPresentation(
                mode: .off,
                headline: "Continuity Mode is off",
                body: Self.consentBody,
                primaryButtonTitle: "Enable Continuity Mode",
                secondaryButtonTitle: nil,
                riskWarning: nil,
                targetDisclosure: nil,
                accessibilitySummary: "Continuity Mode is off. \(Self.consentBody)",
                relativeTime: nil,
                sessionLines: [],
                suggestionLine: nil)
        case .scanning:
            return ContinuityPresentation(
                mode: .scanning,
                headline: "Looking for recent work…",
                body: "Checking recent Claude Code and Codex sessions.",
                primaryButtonTitle: "Refresh",
                secondaryButtonTitle: nil,
                riskWarning: nil,
                targetDisclosure: nil,
                accessibilitySummary: "Scanning for recent sessions",
                relativeTime: nil,
                sessionLines: [],
                suggestionLine: nil)
        case .noRecentSession:
            return ContinuityPresentation(
                mode: .noRecentSession,
                headline: "No recent work",
                body: Self.noSessionBody,
                primaryButtonTitle: "Refresh",
                secondaryButtonTitle: nil,
                riskWarning: nil,
                targetDisclosure: nil,
                accessibilitySummary: Self.noSessionBody,
                relativeTime: nil,
                sessionLines: [],
                suggestionLine: nil)
        case .ready(let sessions, let suggestion):
            let lines = sessions.map { summary in
                SessionLine(
                    id: summary.id,
                    title: "\(summary.provider.displayName) · \(summary.projectName)",
                    subtitle: relativeTime(from: summary.modifiedAt, now: now))
            }
            if let suggestion {
                return atRiskPresentation(
                    sessions: lines, suggestion: suggestion, now: now)
            }
            return ContinuityPresentation(
                mode: .ready,
                headline: "Ready for a handoff",
                body: "Pick a recent session and prepare a local handoff without re-explaining the project.",
                primaryButtonTitle: "Prepare handoff",
                secondaryButtonTitle: "Refresh",
                riskWarning: nil,
                targetDisclosure: nil,
                accessibilitySummary: "Ready for a handoff. \(lines.count) recent sessions.",
                relativeTime: lines.first?.subtitle,
                sessionLines: lines,
                suggestionLine: nil)
        case .failed(let message):
            return ContinuityPresentation(
                mode: .failed,
                headline: "Could not scan sessions",
                body: message,
                primaryButtonTitle: "Try again",
                secondaryButtonTitle: nil,
                riskWarning: nil,
                targetDisclosure: nil,
                accessibilitySummary: message,
                relativeTime: nil,
                sessionLines: [],
                suggestionLine: nil)
        }
    }

    static let consentBody =
        "QuotaBar will read recent Claude Code and Codex conversation text only after you enable this. Text stays in memory and is never sent."
    static let noSessionBody =
        "No recent Claude Code or Codex work found in the last 24 hours."
    static let riskReviewWarning =
        "Review carefully; pattern checks cannot prove content is safe."
    static let estimatedPaceDisclosure =
        "Target capacity uses an estimated pace."
    static let copySuccess = "Handoff copied"
    static let commandCopySuccess = "Launch command copied"
    static let gitUnavailablePrefix = "Git evidence unavailable"

    // MARK: - Suggestion card copy

    static func proactiveHeadline(for suggestion: ContinuitySuggestion) -> String {
        switch suggestion.reason {
        case .forecastRunningOut(let emptyIn, _):
            if let emptyIn {
                return "\(suggestion.source.displayName) may run out in about \(formatDuration(emptyIn))."
            }
            return "\(suggestion.source.displayName) may run out before this work is finished."
        case .cannotFitTypicalFeature:
            return "\(suggestion.source.displayName) may run out before this work is finished."
        }
    }

    static func proactiveBody(for suggestion: ContinuitySuggestion) -> String {
        let capacity = String(format: "%.1f", suggestion.targetCapacityHours)
        var body =
            "\(suggestion.target.displayName) has about \(capacity) hours available. Prepare a handoff without re-explaining the project."
        if suggestion.targetRateEstimated {
            body += " " + estimatedPaceDisclosure
        }
        return body
    }

    // MARK: - Private

    private static func atRiskPresentation(
        sessions: [SessionLine],
        suggestion: ContinuitySuggestion,
        now: Date
    ) -> ContinuityPresentation {
        let headline = proactiveHeadline(for: suggestion)
        let body = proactiveBody(for: suggestion)
        var disclosure: String? = "Suggested target: \(suggestion.target.displayName)"
        if suggestion.targetRateEstimated {
            disclosure = (disclosure ?? "") + " · " + estimatedPaceDisclosure
        }
        return ContinuityPresentation(
            mode: .atRisk,
            headline: headline,
            body: body,
            primaryButtonTitle: "Prepare handoff",
            secondaryButtonTitle: "Refresh",
            riskWarning: nil,
            targetDisclosure: disclosure,
            accessibilitySummary: "\(headline) \(body)",
            relativeTime: sessions.first?.subtitle,
            sessionLines: sessions,
            suggestionLine: "\(suggestion.source.displayName) → \(suggestion.target.displayName)")
    }

    private static func previewPresentation(
        preview: HandoffPack?,
        now: Date
    ) -> ContinuityPresentation {
        let risks = preview?.risks ?? []
        let warning = risks.isEmpty ? nil : riskReviewWarning
        var disclosure: String?
        if let preview {
            disclosure = "Handoff to \(preview.target.displayName)"
        }
        return ContinuityPresentation(
            mode: .preview,
            headline: "Review handoff",
            body: "Edit the objective and previous state, then copy when ready. Nothing is sent automatically.",
            primaryButtonTitle: "Copy handoff",
            secondaryButtonTitle: "Close preview",
            riskWarning: warning,
            targetDisclosure: disclosure,
            accessibilitySummary: "Handoff preview. \(warning ?? "No risk patterns detected.")",
            relativeTime: nil,
            sessionLines: [],
            suggestionLine: nil)
    }

    static func relativeTime(from date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "just now" }
        if seconds < 3_600 { return "\(seconds / 60) min ago" }
        if seconds < 86_400 { return "\(seconds / 3_600) h ago" }
        return "\(seconds / 86_400) d ago"
    }

    private static func formatDuration(_ interval: TimeInterval) -> String {
        let minutes = Int((interval / 60).rounded())
        if minutes < 60 { return "\(max(minutes, 1)) minutes" }
        let hours = interval / 3600
        if hours < 10 { return String(format: "%.1f hours", hours) }
        return String(format: "%.0f hours", hours)
    }
}
