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
    var relayCards: [RelayCard] = []

    struct SessionLine: Equatable, Identifiable, Sendable {
        let id: String
        let title: String
        let subtitle: String
    }

    /// One tracked handoff, as copy. Says only what local session files show:
    /// a matching session appeared, and when it last changed. Never that the
    /// other assistant is working, succeeding, or finished.
    struct RelayCard: Equatable, Identifiable, Sendable {
        let id: String
        let status: ContinuityRelayStatus
        let headline: String
        let detail: String
        let accessibilityLabel: String
        let canPrepareReturn: Bool
        let candidates: [SessionLine]
    }

    // MARK: - Factory

    static func make(
        state: ContinuityState,
        draft: HandoffDraft?,
        preview: HandoffPack?,
        now: Date,
        relays: [ContinuityRelayReceipt] = []
    ) -> ContinuityPresentation {
        var presentation = base(
            state: state, draft: draft, preview: preview, now: now)
        presentation.relayCards = relayCards(
            relays, sessions: sessions(in: state), now: now)
        return presentation
    }

    private static func sessions(in state: ContinuityState) -> [HandoffSessionSummary] {
        if case .ready(let sessions, _) = state { return sessions }
        return []
    }

    // MARK: - Relay cards

    static func relayCards(
        _ relays: [ContinuityRelayReceipt],
        sessions: [HandoffSessionSummary],
        now: Date
    ) -> [RelayCard] {
        relays.compactMap { receipt -> RelayCard? in
            guard receipt.status != .completed else { return nil }
            let target = receipt.targetProvider.displayName
            let source = receipt.sourceProvider.displayName
            let headline: String
            let detail: String
            var candidates: [SessionLine] = []

            switch receipt.status {
            case .awaitingPickup:
                headline = "Handoff copied to \(target) · waiting for a matching session"
                detail =
                    "Copied \(relativeTime(from: receipt.createdAt, now: now)). QuotaBar will say so when a \(target) session appears in this project."
            case .needsConfirmation:
                headline = "We found multiple \(target) sessions in this project"
                detail = "Pick the one that picked up this handoff, or dismiss the others."
                candidates = receipt.candidateSessionIDs.compactMap { id in
                    guard let match = sessions.first(where: { $0.id == id }) else {
                        return nil
                    }
                    return SessionLine(
                        id: id,
                        title: "\(match.provider.displayName) · \(match.projectName)",
                        subtitle: relativeTime(from: match.modifiedAt, now: now))
                }
            case .active:
                let when = receipt.pickedUpAt ?? receipt.createdAt
                headline = "\(target) picked up this project \(relativeTime(from: when, now: now))"
                detail = activityDetail(receipt, now: now)
            case .returnAvailable:
                headline = "Prepare a return handoff to \(source)"
                detail =
                    "\(source) has capacity again, and \(target) has activity in this project. "
                    + activityDetail(receipt, now: now)
            case .completed:
                return nil
            }

            return RelayCard(
                id: receipt.id,
                status: receipt.status,
                headline: headline,
                detail: detail,
                accessibilityLabel: "\(headline). \(detail)",
                canPrepareReturn: receipt.targetSessionID != nil
                    && (receipt.status == .active || receipt.status == .returnAvailable),
                candidates: candidates)
        }
    }

    /// Session-file evidence only: a transcript changed. Not a progress claim.
    private static func activityDetail(
        _ receipt: ContinuityRelayReceipt, now: Date
    ) -> String {
        guard let last = receipt.lastActivityAt else {
            return "No session activity seen yet."
        }
        return "Last session activity \(relativeTime(from: last, now: now)). QuotaBar cannot tell whether the work is finished."
    }

    private static func base(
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
