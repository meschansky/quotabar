import Foundation

/// Pure one-per-session Continuity alert planning.
enum ContinuityNotificationPlanning {

    struct PlanResult: Equatable, Sendable {
        let alert: NotificationPlanning.Alert?
        let memory: ContinuityAlertMemory
    }

    static func plan(
        suggestion: ContinuitySuggestion?,
        continuityEnabled: Bool,
        continuityAlertsEnabled: Bool,
        globalAlertsEnabled: Bool,
        memory: ContinuityAlertMemory,
        now: Date = Date()
    ) -> PlanResult {
        guard continuityEnabled,
              continuityAlertsEnabled,
              globalAlertsEnabled,
              let suggestion else {
            return PlanResult(alert: nil, memory: memory)
        }

        let suggestionID = suggestion.id
        if memory.lastSuggestionID == suggestionID {
            return PlanResult(alert: nil, memory: memory)
        }

        let alert = NotificationPlanning.Alert(
            id: "continuity:\(suggestionID)",
            kind: .continuity,
            title: "Handoff available",
            body: body(for: suggestion))

        var next = memory
        next.lastSuggestionID = suggestionID
        next.lastDeliveredAt = now
        return PlanResult(alert: alert, memory: next)
    }

    static func body(for suggestion: ContinuitySuggestion) -> String {
        let source = suggestion.source.displayName
        let target = suggestion.target.displayName
        let capacity = String(format: "%.1f", suggestion.targetCapacityHours)

        let lead: String
        switch suggestion.reason {
        case .forecastRunningOut(let emptyIn, _):
            if let emptyIn {
                lead = "\(source) may run out in about \(formatDuration(emptyIn))."
            } else {
                lead = "\(source) may run out before this work is finished."
            }
        case .cannotFitTypicalFeature:
            lead = "\(source) may not have room for a typical feature."
        }

        return "\(lead) \(target) has about \(capacity) hours available. Open QuotaBar to prepare a handoff."
    }

    private static func formatDuration(_ interval: TimeInterval) -> String {
        let minutes = Int((interval / 60).rounded())
        if minutes < 60 { return "\(max(minutes, 1)) minutes" }
        let hours = interval / 3600
        if hours < 10 { return String(format: "%.1f hours", hours) }
        return String(format: "%.0f hours", hours)
    }
}
