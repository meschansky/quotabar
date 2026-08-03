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
              calendar: Calendar = .current) -> [Alert] {
        var alerts: [Alert] = []

        for provider in ProviderID.allCases {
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

                if alarmable, forecast.state == .unsafe, !record.notifiedUnsafe {
                    record.notifiedUnsafe = true
                    alerts.append(Alert(id: key, kind: .runningOut,
                                        title: title(provider, forecast),
                                        body: runningOutBody(provider, forecast,
                                                             advisor: advisor,
                                                             now: now)))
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
                                   calendar: calendar) {
            alerts.append(alert)
        }
        return alerts
    }

    // MARK: - Switch suggestion

    private func switchAlert(advisor: AdvisorSummary, memory: inout Memory,
                             now: Date, calendar: Calendar) -> Alert? {
        guard advisor.taskSizes != nil, let best = advisor.recommended?.provider else {
            return nil
        }
        defer { memory.lastBest = best }

        let today = GeminiProvider.localDay(for: now, calendar: calendar)
        guard let previous = memory.lastBest, previous != best,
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
        "\(provider.displayName) \(forecast.label) at "
            + "\(Int(Statistics.roundHalfToEven(forecast.usedPercent)))%"
    }

    /// Names the provider, why, when it resets, and where to go instead.
    private func runningOutBody(_ provider: ProviderID, _ forecast: UsageForecast,
                                advisor: AdvisorSummary, now: Date) -> String {
        var parts: [String] = []
        if let emptyIn = forecast.emptyIn {
            parts.append("Runs out in about "
                         + UsageCoordinator.shortDuration(emptyIn))
        } else {
            parts.append("Forecast to run out before it resets")
        }
        parts.append(resetPhrase(forecast, now: now))
        if let fallback = fallback(besides: provider, advisor: advisor) {
            parts.append("Use \(fallback.displayName) instead")
        }
        return parts.joined(separator: ". ") + "."
    }

    private func thresholdBody(_ provider: ProviderID, _ forecast: UsageForecast,
                               advisor: AdvisorSummary, now: Date) -> String {
        var parts = ["\(Int(Statistics.roundHalfToEven(forecast.usedPercent)))% of "
                     + "\(provider.displayName)'s \(forecast.label) window is used"]
        parts.append(resetPhrase(forecast, now: now))
        if let fallback = fallback(besides: provider, advisor: advisor) {
            parts.append("Use \(fallback.displayName) instead")
        }
        return parts.joined(separator: ". ") + "."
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
                          advisor: AdvisorSummary) -> ProviderID? {
        advisor.ranked.first { $0.provider != provider && !$0.approximate }?.provider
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
