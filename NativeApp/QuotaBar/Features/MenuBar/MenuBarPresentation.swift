import Foundation

/// Everything the menu bar shows, derived once and rendered verbatim.
///
/// Pure and `Equatable` so the wording, colours and ordering can be tested
/// without a running app.
struct MenuBarPresentation: Equatable, Sendable {

    /// Calm below 60, caution up to the live threshold, then critical.
    enum Tint: Equatable, Sendable {
        case calm, caution, critical, unavailable
    }

    struct Window: Equatable, Identifiable, Sendable {
        let label: String
        let usedPercent: Double
        let resetsAt: Date?
        let approximate: Bool
        let forecast: UsageForecast?
        let threshold: Double

        var id: String { label }

        /// "41%", or "~41%" when the number is inferred rather than reported.
        var percentText: String {
            let rounded = Int(Statistics.roundHalfToEven(usedPercent))
            return approximate ? "~\(rounded)%" : "\(rounded)%"
        }

        /// Forecast extension for the capacity bar. Approximate windows are
        /// suppressed here so no view can accidentally render inferred data as
        /// a measured projection.
        var projectedPercent: Double? {
            approximate ? nil : forecast?.projectedPercent
        }

        var noteText: String {
            if approximate {
                return "Estimated — no forecast on inferred numbers"
            }
            guard let forecast else { return "Gathering data…" }
            switch forecast.state {
            case .unsafe:
                guard let emptyIn = forecast.emptyIn else { return "Gathering data…" }
                var text = "Empty in ~\(UsageCoordinator.shortDuration(emptyIn))"
                if let leadTime = forecast.leadTime {
                    text += " — \(UsageCoordinator.shortDuration(leadTime)) before reset"
                }
                return text
            case .tight:
                guard let emptyIn = forecast.emptyIn else { return "Gathering data…" }
                return "Empty in ~\(UsageCoordinator.shortDuration(emptyIn))"
            case .safe:
                if let rate = forecast.rate, rate < ForecastEngine.idleRate {
                    return "No meaningful burn"
                }
                if let spare = forecast.sparePercent {
                    return "On pace · \(Int(Statistics.roundHalfToEven(spare)))% spare at reset"
                }
                return "On pace"
            case .gathering:
                return "Gathering data…"
            }
        }

        var noteTint: RGB {
            if approximate { return Palette.faint }
            return switch forecast?.state {
            case .unsafe: Palette.over
            case .tight: Palette.watch
            case .safe: Palette.tertiary
            case .gathering, .none: Palette.faint
            }
        }

        func countdown(at now: Date) -> String? {
            guard let resetsAt else { return nil }
            let remaining = resetsAt.timeIntervalSince(now)
            guard remaining > 0 else { return "resetting" }
            return "resets in \(UsageCoordinator.shortDuration(remaining))"
        }
    }

    struct Row: Equatable, Identifiable, Sendable {
        let provider: ProviderID
        let status: ProviderStatus
        /// "stale 12m", "codex CLI not found" — never a bare error dump.
        let detail: String
        let windows: [Window]

        var id: ProviderID { provider }
        var name: String { provider.displayName }

        /// True when this row has nothing to show but a reason.
        var isUnavailable: Bool { windows.isEmpty }
    }

    struct Recommendation: Equatable, Sendable {
        let provider: ProviderID
        let capacityHours: Double
        let approximate: Bool
        let estimated: Bool
        let fallback: ProviderID?
        let fallbackCapacityHours: Double?
        let fallbackApproximate: Bool
        let fallbackEstimated: Bool
    }

    /// "41%" or an em dash when nothing could be read at all.
    let title: String
    let tint: Tint
    /// Set when any window is forecast to run dry before it resets.
    let showsWarning: Bool
    let accessibilityLabel: String
    let rows: [Row]
    let recommendation: Recommendation?
    let readiness: [TaskSize: Readiness]
    let isLearning: Bool
    let threshold: Double

    init(snapshots: [UsageSnapshot],
         forecasts: [ProviderID: [UsageForecast]] = [:],
         advisor: AdvisorSummary = AdvisorSummary(),
         threshold: Double = UsageThresholds.warningPercent,
         now: Date = Date()) {

        self.threshold = threshold

        // Providers always appear in the same order, whatever order they
        // finished refreshing in.
        rows = ProviderID.allCases.compactMap { provider in
            guard let snapshot = snapshots.first(where: { $0.provider == provider })
            else { return nil }
            let windowForecasts = forecasts[provider] ?? []
            return Row(
                provider: provider,
                status: snapshot.status,
                detail: snapshot.detail,
                windows: snapshot.windows.map { window in
                    Window(label: window.label, usedPercent: window.usedPercent,
                           resetsAt: window.resetsAt, approximate: window.approximate,
                           forecast: windowForecasts.first { $0.label == window.label },
                           threshold: threshold)
                })
        }

        let live = snapshots.filter(\.hasUsableUsage)
        let activeWindows = live.flatMap { snapshot in
            snapshot.windows.map { (snapshot.provider, $0) }
        }
        let worst = activeWindows.max { $0.1.usedPercent < $1.1.usedPercent }
        let unsafeSomewhere = live.contains { snapshot in
            snapshot.windows.contains { window in
                guard !window.approximate else { return false }
                return forecasts[snapshot.provider]?.contains {
                    $0.label == window.label && $0.state == .unsafe
                } ?? false
            }
        }

        showsWarning = unsafeSomewhere
        if let worst {
            let window = worst.1
            let rounded = Int(Statistics.roundHalfToEven(window.usedPercent))
            title = window.approximate ? "~\(rounded)%" : "\(rounded)%"
            if unsafeSomewhere || window.usedPercent >= threshold {
                tint = .critical
            } else if window.usedPercent >= 60 {
                tint = .caution
            } else {
                tint = .calm
            }
            let amount = window.approximate
                ? "approximately \(rounded) percent used"
                : "\(rounded) percent used"
            accessibilityLabel = "QuotaBar, \(amount)"
                + (unsafeSomewhere ? ", running out before reset" : "")
        } else {
            // Every provider failed, or none is connected: say nothing rather
            // than imply zero usage.
            title = "—"
            tint = .unavailable
            accessibilityLabel = "QuotaBar, no data"
        }

        // The advisor stays silent until it has learned enough to be useful.
        if let best = advisor.recommended {
            let next = advisor.fallback
            recommendation = Recommendation(
                provider: best.provider, capacityHours: best.capacityHours,
                approximate: best.approximate, estimated: best.estimated,
                fallback: next?.provider, fallbackCapacityHours: next?.capacityHours,
                fallbackApproximate: next?.approximate ?? false,
                fallbackEstimated: next?.estimated ?? false)
        } else {
            recommendation = nil
        }
        readiness = advisor.taskSizes == nil ? [:] : advisor.recommendedReadiness
        isLearning = advisor.taskSizes == nil
    }
}

extension MenuBarPresentation.Recommendation {
    var headline: String { "Use \(provider.displayName) now" }

    var capacityChip: String {
        "≈\(Self.hours(capacityHours)) left at your pace\(tag)"
    }

    var overviewCapacityChip: String {
        "≈\(Self.hours(capacityHours)) of your typical work\(tag)"
    }

    var fallbackLine: String? {
        guard let fallback, let hours = fallbackCapacityHours else { return nil }
        return "Fallback \(fallback.displayName) ≈\(Self.hours(hours))"
            + fallbackTag
            + " · from your typical session lengths"
    }

    /// "Use Codex now (≈9h) · fallback Grok (≈6h)"
    var summary: String {
        var text = "Use \(provider.displayName) now (≈\(Self.hours(capacityHours)))\(tag)"
        if let fallback, let hours = fallbackCapacityHours {
            text += " · fallback \(fallback.displayName) (≈\(Self.hours(hours)))"
                + fallbackTag
        }
        return text
    }

    /// Discloses when a figure is inferred rather than measured.
    var tag: String {
        Self.tag(approximate: approximate, estimated: estimated)
    }

    var fallbackTag: String {
        Self.tag(approximate: fallbackApproximate, estimated: fallbackEstimated)
    }

    private static func tag(approximate: Bool, estimated: Bool) -> String {
        var parts: [String] = []
        if approximate { parts.append("approx") }
        if estimated { parts.append("est.") }
        return parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))"
    }

    static func hours(_ value: Double) -> String {
        if value >= 192 { return "8d+" }
        let minutes = Int(Statistics.roundHalfToEven(value * 60))
        let (hours, remainder) = minutes.quotientAndRemainder(dividingBy: 60)
        if hours > 0 && remainder > 0 { return "\(hours)h \(remainder)m" }
        if hours > 0 { return "\(hours)h" }
        return "\(remainder)m"
    }
}

extension MenuBarPresentation {
    /// The redesign renders these as separate chips; the existing joined
    /// summary remains for provider detail until its own redesign step.
    var readinessChips: [(TaskSize, Readiness)] {
        TaskSize.allCases.compactMap { size in
            readiness[size].map { (size, $0) }
        }
    }

    /// "Ready for: quick fix ✓ · feature ✓ · long run ✗"
    var readinessSummary: String? {
        guard !readiness.isEmpty else { return nil }
        let marks = TaskSize.allCases.compactMap { size -> String? in
            guard let verdict = readiness[size] else { return nil }
            let mark = switch verdict {
            case .ready: "✓"
            case .notReady: "✗"
            case .unknown: "?"
            }
            return "\(size.rawValue) \(mark)"
        }
        return marks.isEmpty ? nil : "Ready for: " + marks.joined(separator: " · ")
    }
}
