import Foundation
import UserNotifications

/// Decides what to say and when — with no reference to UserNotifications, so
/// every debounce rule can be tested without scheduling anything.
struct NotificationPlanning: Sendable {

    enum Kind: Equatable, Sendable {
        /// Forecast to run dry before the window resets.
        case runningOut
        /// Crossed the user's warning threshold.
        case threshold
        /// A tracked window rolled into a fresh billing period.
        case reset
        /// The provider you were relying on can no longer finish a feature.
        case switchProvider
    }

    struct Alert: Equatable, Sendable, Identifiable {
        /// Stable per provider, window and billing period, so macOS replaces
        /// rather than stacks repeats.
        let id: String
        let kind: Kind
        let title: String
        let body: String
    }

    /// What has already been said, carried between refreshes and launches.
    struct Memory: Codable, Equatable, Sendable {
        var alerts: [String: AlertRecord] = [:]
        var lastBest: ProviderID?
        /// Local day of the last switch suggestion — at most one per day.
        var lastSwitchDay: String?
    }

    func plan(snapshots: [UsageSnapshot],
              forecasts: [ProviderID: [UsageForecast]],
              advisor: AdvisorSummary,
              memory: inout Memory,
              now: Date,
              threshold: Double = UsageThresholds.warningPercent,
              forecastAlertsEnabled: Bool = true,
              enabledProviders: Set<ProviderID> = Set(ProviderID.allCases),
              calendar: Calendar = .current) -> [Alert] {
        var alerts: [Alert] = []

        for provider in ProviderID.allCases where enabledProviders.contains(provider) {
            guard let snapshot = snapshots.first(where: { $0.provider == provider }),
                  snapshot.hasUsableUsage,
                  let windowForecasts = forecasts[provider] else { continue }

            for forecast in windowForecasts {
                guard let window = snapshot.window(labelled: forecast.label) else {
                    continue
                }
                let key = UsageCoordinator.alertKey(provider: provider, window: window)
                var record = memory.alerts[key] ?? AlertRecord()

                if forecast.state != .unsafe { record.notifiedUnsafe = false }
                // Re-arm below the rearm line, not at the threshold itself, so
                // wobble across the boundary cannot re-fire the alert.
                if forecast.usedPercent < UsageThresholds.rearmPercent {
                    record.notifiedThreshold = false
                }

                // An inferred number is never certain enough to alarm someone,
                // and a window still learning has no forecast to trust.
                let alarmable = !window.approximate && forecast.state != .gathering

                if alarmable, !record.notifiedReset,
                   isReset(provider: provider, window: window, key: key,
                           memory: memory) {
                    record.notifiedReset = true
                    alerts.append(Alert(id: key + ":reset", kind: .reset,
                                        title: resetTitle(provider),
                                        body: resetBody(provider, window)))
                }
                if alarmable, forecastAlertsEnabled, forecast.state == .unsafe,
                   !record.notifiedUnsafe {
                    record.notifiedUnsafe = true
                    alerts.append(Alert(id: key, kind: .runningOut,
                                        title: title(provider, forecast),
                                        body: runningOutBody(provider, forecast,
                                                             advisor: advisor)))
                }
                if alarmable, forecast.usedPercent >= threshold,
                   !record.notifiedThreshold {
                    record.notifiedThreshold = true
                    alerts.append(Alert(id: key + ":threshold", kind: .threshold,
                                        title: title(provider, forecast),
                                        body: thresholdBody(provider, forecast,
                                                            advisor: advisor,
                                                            now: now)))
                }

                record.state = forecast.state
                memory.alerts[key] = record
            }
        }

        if let alert = switchAlert(advisor: advisor, memory: &memory, now: now,
                                   calendar: calendar,
                                   enabledProviders: enabledProviders) {
            alerts.append(alert)
        }
        return alerts
    }

    private func isReset(provider: ProviderID, window: UsageWindow, key: String,
                         memory: Memory) -> Bool {
        guard window.usedPercent < ForecastEngine.resetDrop,
              let currentReset = window.resetsAt else { return false }
        let prefix = "\(provider.rawValue):\(window.label):"
        let priorReset = memory.alerts.keys.compactMap { storedKey -> Date? in
            guard storedKey != key, storedKey.hasPrefix(prefix),
                  let seconds = TimeInterval(storedKey.dropFirst(prefix.count)),
                  seconds > 0 else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }.max()
        guard let priorReset else { return false }
        return currentReset.timeIntervalSince(priorReset) > ForecastEngine.resetAdvance
    }

    // MARK: - Switch suggestion

    private func switchAlert(advisor: AdvisorSummary, memory: inout Memory,
                             now: Date, calendar: Calendar,
                             enabledProviders: Set<ProviderID>) -> Alert? {
        guard advisor.taskSizes != nil, let best = advisor.recommended?.provider else {
            return nil
        }
        guard enabledProviders.contains(best) else { return nil }
        defer { memory.lastBest = best }

        let today = GeminiProvider.localDay(for: now, calendar: calendar)
        guard let previous = memory.lastBest, previous != best,
              enabledProviders.contains(previous),
              memory.lastSwitchDay != today,
              advisor.readiness[previous]?[.feature] == .notReady,
              advisor.readiness[best]?[.feature] == .ready
        else { return nil }

        memory.lastSwitchDay = today
        return Alert(id: "switch:\(today)", kind: .switchProvider,
                     title: "\(previous.displayName) can't finish a feature",
                     body: "\(previous.displayName) no longer has room for a "
                         + "typical feature. \(best.displayName) does — switch to it.")
    }

    // MARK: - Wording

    private func title(_ provider: ProviderID, _ forecast: UsageForecast) -> String {
        "\(provider.displayName) · \(UsageWindow.spokenName(for: forecast.label)) at "
            + "\(Int(Statistics.roundHalfToEven(forecast.usedPercent)))%"
    }

    /// Names the provider, why, when it resets, and where to go instead.
    private func runningOutBody(_ provider: ProviderID, _ forecast: UsageForecast,
                                advisor: AdvisorSummary) -> String {
        var parts: [String] = []
        if let leadTime = forecast.leadTime {
            parts.append("On pace to run out \(proseDuration(leadTime)) before reset")
        } else {
            parts.append("Forecast to run out before it resets")
        }
        if let fallback = fallback(besides: provider, advisor: advisor) {
            let disclosure = fallback.estimated ? " (est.)" : ""
            let capacity = MenuBarPresentation.Recommendation.hours(
                fallback.capacityHours)
            parts.append("\(fallback.provider.displayName) has "
                         + "≈\(capacity) available\(disclosure) "
                         + "— switch now to stay unblocked")
        }
        return parts.joined(separator: ". ") + "."
    }

    private func thresholdBody(_ provider: ProviderID, _ forecast: UsageForecast,
                               advisor: AdvisorSummary, now: Date) -> String {
        var parts = ["\(Int(Statistics.roundHalfToEven(forecast.usedPercent)))% of "
                     + "\(provider.displayName)'s "
                     + "\(UsageWindow.spokenName(for: forecast.label)) is used"]
        parts.append(resetPhrase(forecast, now: now))
        if let fallback = fallback(besides: provider, advisor: advisor) {
            parts.append("Use \(fallback.provider.displayName) instead")
        }
        return parts.joined(separator: ". ") + "."
    }

    private func resetTitle(_ provider: ProviderID) -> String {
        "\(provider.displayName) reset — window is fresh"
    }

    private func resetBody(_ provider: ProviderID, _ window: UsageWindow) -> String {
        let percent = Int(Statistics.roundHalfToEven(window.usedPercent))
        return "The \(window.spokenName) reset with \(percent)% used. "
            + "Safe to move long-running work back to \(provider.displayName)."
    }

    private func proseDuration(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(1, Int(max(0, seconds) / 60))
        guard totalMinutes >= 60 else {
            return "\(totalMinutes) minute\(totalMinutes == 1 ? "" : "s")"
        }
        let (hours, minutes) = totalMinutes.quotientAndRemainder(dividingBy: 60)
        let hourText = "\(hours) hour\(hours == 1 ? "" : "s")"
        guard minutes > 0 else { return hourText }
        return hourText + " \(minutes) minute\(minutes == 1 ? "" : "s")"
    }

    private func resetPhrase(_ forecast: UsageForecast, now: Date) -> String {
        guard let resetsAt = forecast.resetsAt else { return "No reset scheduled" }
        let remaining = resetsAt.timeIntervalSince(now)
        guard remaining > 0 else { return "Resetting now" }
        return "Resets in \(UsageCoordinator.shortDuration(remaining))"
    }

    /// The best alternative that is not the provider in trouble, and not an
    /// approximation.
    private func fallback(besides provider: ProviderID,
                          advisor: AdvisorSummary) -> RankedProvider? {
        advisor.ranked.first { $0.provider != provider && !$0.approximate }
    }
}

/// Schedules what `NotificationPlanning` decided.
@MainActor
final class NotificationService {

    /// Set once the user has been asked, so a refusal is never re-asked
    /// automatically.
    private(set) var hasRequestedAuthorization = false
    private(set) var isAuthorized = false

    private let center: UNUserNotificationCenter?

    init(center: UNUserNotificationCenter? = .current()) {
        self.center = center
    }

    /// Asks only when the user has enabled alerts — never at launch.
    ///
    /// Uses the completion-handler API rather than the `async` one on purpose:
    /// `UNUserNotificationCenter` is not `Sendable` on every SDK this builds
    /// against, so awaiting its async methods would send it out of this actor.
    /// Calling it synchronously and resuming a continuation keeps it here.
    func requestAuthorizationIfNeeded() async {
        guard let center, !hasRequestedAuthorization else { return }
        hasRequestedAuthorization = true
        isAuthorized = await withCheckedContinuation { continuation in
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    func deliver(_ alerts: [NotificationPlanning.Alert]) {
        guard isAuthorized, let center, !alerts.isEmpty else { return }
        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            let request = UNNotificationRequest(identifier: alert.id,
                                                content: content, trigger: nil)
            center.add(request)
        }
    }
}
