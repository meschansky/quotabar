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

    /// How much of the stack is forecast to run out before it resets. Two KPI
    /// cards read from this one value, so the headline capacity figure can
    /// never look calm while the risk count is shouting.
    enum RiskLevel: Equatable, Sendable {
        case clear, elevated, high

        init(atRiskCount: Int) {
            self = atRiskCount == 0 ? .clear : (atRiskCount >= 3 ? .high : .elevated)
        }

        /// The capacity figure stays neutral under mild pressure; only a stack
        /// with several windows at risk makes the total itself misleading.
        var capacityTint: RGB {
            switch self {
            case .clear: Palette.ok
            case .elevated: Palette.foreground
            case .high: Palette.watch
            }
        }

        var riskTint: RGB {
            switch self {
            case .clear: Palette.ok
            case .elevated: Palette.watch
            case .high: Palette.over
            }
        }
    }

    /// One headline figure across the top of the screen.
    struct KPI: Equatable, Identifiable, Sendable {
        let id: String
        let label: String
        let value: String
        /// The qualifier beside the number ("across providers", "/mo").
        let unit: String?
        let sub: String?
        let tint: RGB
        let subTint: RGB

        var accessibilityLabel: String {
            [label.lowercased(), value, unit, sub]
                .compactMap { $0 }.joined(separator: ", ")
        }
    }

    /// One window's bar inside a provider row.
    struct WindowBar: Equatable, Identifiable, Sendable {
        let label: String
        let usedPercent: Double
        let projectedPercent: Double?
        let percentText: String
        let threshold: Double
        let tint: RGB

        var id: String { label }
    }

    /// A provider's line in the Overview table: every window it reports, the
    /// measured pace, and when the soonest of them refills.
    struct ProviderRow: Equatable, Identifiable, Sendable {
        let provider: ProviderID
        let status: ProviderStatus?
        let percentText: String
        let worstTint: RGB?
        let windows: [WindowBar]
        /// "runs dry 39m early", "on pace" — the note, short enough for a cell.
        let shortNote: String
        let shortNoteTint: RGB
        /// "6.5%/h", or an em dash when there is no measured pace to state.
        let burnText: String
        let resetInText: String?
        /// "at 10:26".
        let resetAtText: String?
        let accessibilityLabel: String

        var id: ProviderID { provider }
        var isUnavailable: Bool { windows.isEmpty }
    }

    /// One provider's slice of the monthly total, for the stacked spend bar.
    struct SpendSegment: Equatable, Identifiable, Sendable {
        let provider: ProviderID
        let fraction: Double
        /// "Claude $100.00".
        let label: String

        var id: ProviderID { provider }
    }

    struct Reset: Equatable, Identifiable, Sendable {
        let id: String
        let inText: String
        let label: String
        /// "Claude 5h" — the same reset, named for a column too narrow for the
        /// spoken form.
        let shortLabel: String
        let atText: String
        let usedPercent: Double
        let tint: RGB
    }

    struct Spend: Equatable, Sendable {
        let totalMonthlyText: String?
        let planCountText: String?
        let recoverableText: String?
        let recoverableNote: String?
        let fallbackText: String?
        /// Empty unless every priced plan shares one currency — a stacked bar
        /// of unlike currencies would imply a conversion nobody supplied.
        let segments: [SpendSegment]
    }

    let dateText: String
    /// "Alert threshold 85%" — stated on the screen whose colours it governs.
    let thresholdText: String
    let banner: Banner?
    let isLearning: Bool
    let learningText: String?
    let kpis: [KPI]
    let providerRows: [ProviderRow]
    let resets: [Reset]
    let spend: Spend?

    /// Providers that cannot report until the user signs in or installs
    /// something, each already carrying the command that fixes it in
    /// `shortNote`. Empty once every enabled provider reports usage, so the
    /// dashboard shows setup guidance exactly while it is still needed.
    var setupRows: [ProviderRow] { providerRows.filter(\.isUnavailable) }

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
        thresholdText = "Alert threshold "
            + "\(Int(Statistics.roundHalfToEven(threshold)))%"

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

        providerRows = providers.map { provider in
            Self.providerRow(provider: provider, snapshots: snapshots,
                             forecasts: forecasts, threshold: threshold,
                             now: now, locale: locale, timeZone: timeZone)
        }
        resets = Self.resets(snapshots: snapshots, threshold: threshold,
                             now: now, locale: locale, timeZone: timeZone)

        let report = SubscriptionReportPresentation(rows: subscriptionRows)
        spend = Spend(totalMonthlyText: report.totalMonthlyText,
                      planCountText: report.planCountText,
                      recoverableText: report.recoverableText,
                      recoverableNote: report.recoverableNote,
                      fallbackText: report.priceHint,
                      segments: report.spendSegments)
        kpis = Self.kpis(rows: providerRows, snapshots: snapshots,
                         forecasts: forecasts, advisor: advisor,
                         threshold: threshold, spend: spend, resets: resets,
                         providers: providers)
    }

    private static func providerRow(provider: ProviderID,
                                    snapshots: [UsageSnapshot],
                                    forecasts: [ProviderID: [UsageForecast]],
                                    threshold: Double,
                                    now: Date,
                                    locale: Locale,
                                    timeZone: TimeZone) -> ProviderRow {
        guard let snapshot = snapshots.first(where: { $0.provider == provider }),
              snapshot.hasUsableUsage, !snapshot.windows.isEmpty
        else {
            let snapshot = snapshots.first { $0.provider == provider }
            let recovery = recoveryText(provider: provider, snapshot: snapshot)
            return ProviderRow(
                provider: provider,
                status: snapshot?.status,
                percentText: "—",
                worstTint: nil,
                windows: [],
                shortNote: recovery ?? snapshot?.detail ?? "No usage data yet",
                shortNoteTint: Palette.faint,
                burnText: "—",
                resetInText: nil,
                resetAtText: nil,
                accessibilityLabel: "\(provider.displayName), no data, "
                    + (recovery ?? snapshot?.detail ?? "no usage data yet"))
        }

        let windows = snapshot.windows.map { window in
            MenuBarPresentation.Window(
                label: window.label,
                usedPercent: window.usedPercent,
                resetsAt: window.resetsAt,
                approximate: window.approximate,
                forecast: forecasts[provider]?.first { $0.label == window.label },
                threshold: threshold)
        }
        // Same choice the rail and the menu bar make: the tightest window is
        // the one that decides whether this provider is usable right now.
        let worst = windows.max { $0.usedPercent < $1.usedPercent }
        // The soonest refill, not the worst window's — this column answers
        // "when does anything change?".
        let soonest = windows.compactMap { window -> (Date, MenuBarPresentation.Window)? in
            window.resetsAt.map { ($0, window) }
        }.min { $0.0 < $1.0 }?.1

        let burn = worst?.burnText.map { text in
            provider.usageProvenance == "estimated" ? "~" + text : text
        } ?? nil

        return ProviderRow(
            provider: provider,
            status: snapshot.status,
            percentText: worst?.percentText ?? "—",
            worstTint: worst.map {
                Palette.zone(percent: $0.usedPercent, threshold: threshold)
            },
            windows: windows.map { window in
                WindowBar(label: window.label,
                          usedPercent: window.usedPercent,
                          projectedPercent: window.projectedPercent,
                          percentText: window.percentText,
                          threshold: threshold,
                          tint: Palette.zone(percent: window.usedPercent,
                                             threshold: threshold))
            },
            shortNote: worst.map(shortNote) ?? "",
            shortNoteTint: worst?.noteTint ?? Palette.faint,
            burnText: burn ?? "—",
            resetInText: soonest?.countdown(at: now, style: .bare),
            resetAtText: soonest?.resetsAt.map {
                "at " + resetTimeText($0, remaining: $0.timeIntervalSince(now),
                                      locale: locale, timeZone: timeZone)
            },
            accessibilityLabel: accessibilityLabel(
                provider: provider, windows: windows, now: now))
    }

    /// The long forecast note compressed to fit a table cell. The full wording
    /// still appears on the provider page; this is the same fact, shorter.
    private static func shortNote(_ window: MenuBarPresentation.Window) -> String {
        if window.approximate { return "estimated" }
        switch window.forecast?.state {
        case .unsafe:
            guard let leadTime = window.forecast?.leadTime else {
                return "runs dry early"
            }
            return "runs dry \(UsageCoordinator.shortDuration(leadTime)) early"
        case .tight: return "tightening"
        case .safe:
            if let rate = window.forecast?.rate, rate < ForecastEngine.idleRate {
                return "no meaningful burn"
            }
            return "on pace"
        case .gathering, .none: return "gathering data"
        }
    }

    private static func accessibilityLabel(
        provider: ProviderID,
        windows: [MenuBarPresentation.Window],
        now: Date
    ) -> String {
        ([provider.displayName]
         + windows.map { window in
             "\(UsageWindow.spokenName(for: window.label)) "
                 + "\(window.percentText), \(window.noteText)"
         }).joined(separator: ", ")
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
                        shortLabel: "\(snapshot.provider.displayName) "
                            + window.label,
                        atText: resetTimeText(resetsAt, remaining: remaining,
                                              locale: locale, timeZone: timeZone),
                        usedPercent: window.usedPercent,
                        tint: Palette.statusDot(percent: window.usedPercent,
                                                threshold: threshold)))
                }
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }

    /// The four figures across the top of Overview.
    ///
    /// Capacity and risk are two readings of one state, so both take their
    /// colour from the same `RiskLevel`: the total can never look calm while
    /// several windows are forecast to run dry.
    private static func kpis(rows: [ProviderRow],
                             snapshots: [UsageSnapshot],
                             forecasts: [ProviderID: [UsageForecast]],
                             advisor: AdvisorSummary,
                             threshold: Double,
                             spend: Spend?,
                             resets: [Reset],
                             providers: [ProviderID]) -> [KPI] {
        let enabled = Set(providers)
        let atRisk = self.atRisk(snapshots: snapshots, forecasts: forecasts,
                                 threshold: threshold, providers: enabled)
        let totalWindows = snapshots
            .filter { enabled.contains($0.provider) && $0.hasUsableUsage }
            .reduce(0) { $0 + $1.windows.count }
        let level = RiskLevel(atRiskCount: atRisk.count)

        return [capacityKPI(advisor: advisor, providers: enabled, level: level),
                riskKPI(atRisk: atRisk, total: totalWindows, level: level),
                nextResetKPI(resets: resets),
                spendKPI(spend: spend)]
    }

    /// Windows forecast to end the period past the user's alert threshold.
    /// Inferred windows are excluded: an estimate is not evidence of risk.
    private static func atRisk(
        snapshots: [UsageSnapshot],
        forecasts: [ProviderID: [UsageForecast]],
        threshold: Double,
        providers: Set<ProviderID>
    ) -> [(provider: ProviderID, window: UsageWindow, forecast: UsageForecast)] {
        snapshots
            .filter { providers.contains($0.provider) && $0.hasUsableUsage }
            .flatMap { snapshot in
                snapshot.windows.compactMap { window in
                    guard !window.approximate,
                          let forecast = forecasts[snapshot.provider]?
                            .first(where: { $0.label == window.label })
                    else { return nil }
                    let projected = forecast.projectedPercent ?? 0
                    guard forecast.state == .unsafe || projected >= threshold
                    else { return nil }
                    return (snapshot.provider, window, forecast)
                }
            }
    }

    private static func capacityKPI(advisor: AdvisorSummary,
                                    providers: Set<ProviderID>,
                                    level: RiskLevel) -> KPI {
        let ranked = advisor.ranked.filter { providers.contains($0.provider) }
        guard !ranked.isEmpty else {
            return KPI(id: "capacity", label: "CAPACITY LEFT", value: "—",
                       unit: "across providers",
                       sub: "Learning your pace…",
                       tint: Palette.tertiary, subTint: Palette.faint)
        }
        let total = ranked.reduce(0) { $0 + $1.capacityHours }
        let inferred = ranked.contains { $0.approximate || $0.estimated }
        return KPI(
            id: "capacity",
            label: "CAPACITY LEFT",
            value: "≈" + MenuBarPresentation.Recommendation.hours(total),
            unit: "across providers",
            sub: ranked.first.map {
                "\($0.provider.displayName) holds the most headroom"
                    + (inferred ? " · partly estimated" : "")
            },
            tint: level.capacityTint,
            subTint: Palette.tertiary)
    }

    private static func riskKPI(
        atRisk: [(provider: ProviderID, window: UsageWindow, forecast: UsageForecast)],
        total: Int,
        level: RiskLevel
    ) -> KPI {
        let sub: String
        if atRisk.isEmpty {
            sub = "nothing forecast to run dry"
        } else if atRisk.count == 1, let leadTime = atRisk[0].forecast.leadTime {
            sub = "\(atRisk[0].provider.displayName) \(atRisk[0].window.label)"
                + " — dry \(UsageCoordinator.shortDuration(leadTime))"
                + " before reset"
        } else {
            sub = atRisk.map { "\($0.provider.displayName) \($0.window.label)" }
                .joined(separator: ", ")
        }
        return KPI(id: "risk",
                   label: "WINDOWS AT RISK",
                   value: "\(atRisk.count)",
                   unit: "of \(total)",
                   sub: sub,
                   tint: level.riskTint,
                   subTint: atRisk.isEmpty ? Palette.tertiary : level.riskTint)
    }

    private static func nextResetKPI(resets: [Reset]) -> KPI {
        guard let next = resets.first else {
            return KPI(id: "reset", label: "NEXT RESET", value: "—", unit: nil,
                       sub: "no reset time reported",
                       tint: Palette.tertiary, subTint: Palette.faint)
        }
        return KPI(id: "reset",
                   label: "NEXT RESET",
                   value: next.inText,
                   unit: next.shortLabel,
                   sub: next.usedPercent >= 60
                       ? "refills a nearly-spent window"
                       : "no pressure on this reset",
                   tint: Palette.foreground,
                   subTint: Palette.tertiary)
    }

    private static func spendKPI(spend: Spend?) -> KPI {
        guard let spend, let total = spend.totalMonthlyText else {
            return KPI(id: "spend", label: "MONTHLY SPEND", value: "—",
                       unit: nil,
                       sub: spend?.fallbackText,
                       tint: Palette.tertiary, subTint: Palette.faint)
        }
        let recoverable = spend.recoverableText.map { $0 + "/mo recoverable" }
        return KPI(id: "spend",
                   label: "MONTHLY SPEND",
                   value: total,
                   unit: "/mo",
                   sub: recoverable ?? spend.planCountText,
                   tint: Palette.foreground,
                   subTint: recoverable == nil ? Palette.tertiary : Palette.watch)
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
