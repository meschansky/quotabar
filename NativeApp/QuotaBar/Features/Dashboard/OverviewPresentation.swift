import Foundation

/// Everything the Overview screen renders, derived without SwiftUI so wording,
/// ordering, colour, and honesty rules stay unit-testable.
struct OverviewPresentation: Equatable, Sendable {

    struct ReadinessChip: Equatable, Identifiable, Sendable {
        let taskSize: TaskSize
        let readiness: Readiness

        var id: TaskSize { taskSize }
    }

    struct Banner: Equatable, Sendable {
        let provider: ProviderID
        let headline: String
        let capacityChip: String
        let detailText: String?
        let readinessChips: [ReadinessChip]
    }

    struct Card: Equatable, Identifiable, Sendable {
        let provider: ProviderID
        let status: ProviderStatus?
        let percentText: String
        let usedPercent: Double?
        let projectedPercent: Double?
        let threshold: Double
        let noteText: String?
        let noteTint: RGB?
        let resetText: String?
        let barTint: RGB?
        let recoveryText: String?

        var id: ProviderID { provider }
    }

    struct Reset: Equatable, Identifiable, Sendable {
        let id: String
        let inText: String
        let label: String
        let atText: String
        let tint: RGB
    }

    struct Spend: Equatable, Sendable {
        let totalMonthlyText: String?
        let planCountText: String?
        let recoverableText: String?
        let recoverableNote: String?
        let fallbackText: String?
    }

    let dateText: String
    let banner: Banner?
    let isLearning: Bool
    let learningText: String?
    let cards: [Card]
    let resets: [Reset]
    let spend: Spend?

    init(snapshots: [UsageSnapshot],
         forecasts: [ProviderID: [UsageForecast]] = [:],
         advisor: AdvisorSummary = AdvisorSummary(),
         threshold: Double = UsageThresholds.warningPercent,
         subscriptionRows: [SubscriptionRow] = [],
         providers: [ProviderID] = ProviderCatalog.usageSupportedIDs,
         now: Date = Date(),
         locale: Locale = .current,
         timeZone: TimeZone = .current) {
        dateText = Self.dateText(now, locale: locale, timeZone: timeZone)

        let menu = MenuBarPresentation(
            snapshots: snapshots, forecasts: forecasts, advisor: advisor,
            threshold: threshold, enabledProviders: Set(providers), now: now)
        isLearning = menu.isLearning
        learningText = menu.isLearning ? "Learning your pace…" : nil
        if !menu.isLearning, let recommendation = menu.recommendation {
            banner = Banner(
                provider: recommendation.provider,
                headline: recommendation.headline,
                capacityChip: recommendation.overviewCapacityChip,
                detailText: Self.bannerDetail(
                    recommendation: recommendation, snapshots: snapshots,
                    forecasts: forecasts),
                readinessChips: menu.readinessChips.map {
                    ReadinessChip(taskSize: $0.0, readiness: $0.1)
                })
        } else {
            banner = nil
        }

        cards = providers.map { provider in
            Self.card(provider: provider, snapshots: snapshots,
                      forecasts: forecasts, threshold: threshold, now: now)
        }
        resets = Self.resets(snapshots: snapshots, threshold: threshold,
                             now: now, locale: locale, timeZone: timeZone)

        let report = SubscriptionReportPresentation(rows: subscriptionRows)
        spend = Spend(totalMonthlyText: report.totalMonthlyText,
                      planCountText: report.planCountText,
                      recoverableText: report.recoverableText,
                      recoverableNote: report.recoverableNote,
                      fallbackText: report.priceHint)
    }

    private static func card(provider: ProviderID,
                             snapshots: [UsageSnapshot],
                             forecasts: [ProviderID: [UsageForecast]],
                             threshold: Double,
                             now: Date) -> Card {
        guard let snapshot = snapshots.first(where: { $0.provider == provider }),
              snapshot.hasUsableUsage,
              let worst = snapshot.windows.max(by: { $0.usedPercent < $1.usedPercent })
        else {
            let snapshot = snapshots.first { $0.provider == provider }
            return Card(provider: provider,
                        status: snapshot?.status,
                        percentText: "—",
                        usedPercent: nil,
                        projectedPercent: nil,
                        threshold: threshold,
                        noteText: nil,
                        noteTint: nil,
                        resetText: nil,
                        barTint: nil,
                        recoveryText: recoveryText(provider: provider,
                                                   snapshot: snapshot))
        }

        let window = MenuBarPresentation.Window(
            label: worst.label,
            usedPercent: worst.usedPercent,
            resetsAt: worst.resetsAt,
            approximate: worst.approximate,
            forecast: forecasts[provider]?.first { $0.label == worst.label },
            threshold: threshold)
        return Card(provider: provider,
                    status: snapshot.status,
                    percentText: window.percentText,
                    usedPercent: window.usedPercent,
                    projectedPercent: window.projectedPercent,
                    threshold: threshold,
                    noteText: window.noteText,
                    noteTint: window.noteTint,
                    resetText: window.countdown(at: now),
                    barTint: Palette.zone(percent: window.usedPercent,
                                          threshold: threshold),
                    recoveryText: nil)
    }

    private static func recoveryText(provider: ProviderID,
                                     snapshot: UsageSnapshot?) -> String? {
        let state: ConnectionState
        switch snapshot?.status {
        case .notConnected, .none:
            state = .notInstalled
        case .error, .stale, .ok:
            state = .unavailable(snapshot?.detail ?? "")
        }
        return RecoveryAction.instruction(for: provider, state: state)
    }

    private static func resets(snapshots: [UsageSnapshot],
                               threshold: Double,
                               now: Date,
                               locale: Locale,
                               timeZone: TimeZone) -> [Reset] {
        snapshots.filter(\.hasUsableUsage)
            .flatMap { snapshot in
                snapshot.windows.compactMap { window -> (Date, Reset)? in
                    guard let resetsAt = window.resetsAt, resetsAt > now else {
                        return nil
                    }
                    let remaining = resetsAt.timeIntervalSince(now)
                    let estimated = window.approximate ? " (estimated)" : ""
                    return (resetsAt, Reset(
                        id: "\(snapshot.provider.rawValue)|\(window.id)",
                        inText: UsageCoordinator.shortDuration(remaining),
                        label: "\(snapshot.provider.displayName) · "
                            + window.spokenName + estimated,
                        atText: resetTimeText(resetsAt, remaining: remaining,
                                              locale: locale, timeZone: timeZone),
                        tint: Palette.statusDot(percent: window.usedPercent,
                                                threshold: threshold)))
                }
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }

    private static func bannerDetail(
        recommendation: MenuBarPresentation.Recommendation,
        snapshots: [UsageSnapshot],
        forecasts: [ProviderID: [UsageForecast]]
    ) -> String? {
        var parts: [String] = []
        if let fallback = recommendation.fallback,
           let hours = recommendation.fallbackCapacityHours {
            parts.append("Fallback \(fallback.displayName) "
                         + "≈\(MenuBarPresentation.Recommendation.hours(hours))"
                         + recommendation.fallbackTag)
        }

        let presented = snapshots.filter(\.hasUsableUsage).flatMap { snapshot in
            snapshot.windows.compactMap { window
                -> (ProviderID, UsageWindow, UsageForecast)? in
                guard !window.approximate,
                      let forecast = forecasts[snapshot.provider]?
                        .first(where: { $0.label == window.label })
                else { return nil }
                return (snapshot.provider, window, forecast)
            }
        }
        if let unsafe = presented
            .filter({ $0.2.state == .unsafe && $0.2.leadTime != nil })
            .max(by: { $0.1.usedPercent < $1.1.usedPercent }),
           let leadTime = unsafe.2.leadTime {
            parts.append("\(unsafe.0.displayName)'s \(unsafe.1.spokenName) "
                         + "is forecast to run dry "
                         + "\(UsageCoordinator.shortDuration(leadTime)) before reset")
        } else if let tightest = presented
            .filter({ $0.2.state == .safe && $0.2.sparePercent != nil })
            .min(by: { ($0.2.sparePercent ?? .greatestFiniteMagnitude)
                < ($1.2.sparePercent ?? .greatestFiniteMagnitude) }),
                  let spare = tightest.2.sparePercent {
            parts.append("\(tightest.0.displayName)'s \(tightest.1.spokenName) has "
                         + "\(Int(Statistics.roundHalfToEven(spare)))% spare at reset")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func dateText(_ date: Date,
                                 locale: Locale,
                                 timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEEE d MMMM · H:mm"
        return formatter.string(from: date)
    }

    private static func resetTimeText(_ date: Date,
                                      remaining: TimeInterval,
                                      locale: Locale,
                                      timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = remaining <= 86_400 ? "H:mm" : "EEE"
        return formatter.string(from: date)
    }
}
