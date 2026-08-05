import Foundation

/// Pure wording for the one alert a spike event is allowed to send, plus the
/// one reminder the user can ask for.
///
/// It takes an assessment and an alert request — never a contributor, a project
/// name, a session key, or a category — because a notification is the least
/// private surface QuotaBar has: macOS shows it on the lock screen, in
/// Notification Centre, and on whatever the user happens to be screen sharing.
/// A body assembled from aggregates cannot leak what it was never handed.
///
/// Debounce lives in `SpikeGuardEngine`, not here: an event asks once, a
/// reminder asks once more, and `SpikeGuardCoordinator.pendingNotifications`
/// is rebuilt every refresh so an alert that is not delivered now is not
/// delivered late. This planner only decides whether the ask is speakable.
enum SpikeGuardNotificationPlanning {

    static func plan(assessment: SpikeGuardAssessment?,
                     request: SpikeAlertRequest?,
                     globalAlertsEnabled: Bool,
                     providerAlertsEnabled: Bool,
                     spikeGuardEnabled: Bool) -> NotificationPlanning.Alert? {
        // Consent can be withdrawn between the refresh that asked and the
        // delivery that would have spoken, so it is checked here too.
        guard spikeGuardEnabled, globalAlertsEnabled, providerAlertsEnabled,
              let request, let assessment, assessment.phase == .active,
              // Every number below is measured or the alert is not sent. The
              // engine cannot reach an active event without a baseline and an
              // in-progress observation, so a missing one means something is
              // wrong — and a spike alert carrying an invented number would be
              // worse than no alert at all.
              let consumed = assessment.consumedPercent,
              consumed >= SpikeGuardLimits.minimumImpactPercent,
              let span = assessment.observedSpan,
              let multiplier = assessment.multiplier
        else { return nil }

        let provider = assessment.key.provider.displayName
        return NotificationPlanning.Alert(
            id: "spike:\(request.eventID.uuidString)"
                + (request.isReminder ? ":reminder" : ""),
            kind: .spike,
            title: request.isReminder
                ? "\(provider) is still spiking"
                : "\(provider) usage spike",
            body: body(consumed: consumed, span: span, multiplier: multiplier,
                       sessionCount: assessment.sessionCount))
    }

    /// A percentage, a span, a multiple of the user's own pace, and a count of
    /// local sessions. Nothing that names one.
    private static func body(consumed: Double, span: TimeInterval,
                             multiplier: Double, sessionCount: Int) -> String {
        var parts = ["\(Int(Statistics.roundHalfToEven(consumed)))% used in "
                     + "\(UsageCoordinator.proseDuration(span)) — "
                     + "\(multiple(multiplier))x your normal pace"]
        // A count of zero is not "0 sessions": with no live evidence there is
        // nothing to say about what might be behind the burn.
        if sessionCount > 0 {
            parts.append("\(sessionCount) local "
                         + "session\(sessionCount == 1 ? "" : "s") "
                         + "may be contributing")
        }
        parts.append("Open QuotaBar to inspect")
        return parts.joined(separator: ". ") + "."
    }

    /// "6x", not "6.0x"; "3.4x", not "3x".
    private static func multiple(_ value: Double) -> String {
        let tenths = (value * 10).rounded()
        guard tenths.truncatingRemainder(dividingBy: 10) != 0 else {
            return "\(Int(tenths / 10))"
        }
        return String(format: "%.1f", tenths / 10)
    }
}
