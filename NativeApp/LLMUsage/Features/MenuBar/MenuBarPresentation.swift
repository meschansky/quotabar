import Foundation

/// Everything the menu bar shows, derived once and rendered verbatim.
///
/// Pure and `Equatable` so the wording, colours and ordering can be tested
/// without a running app.
struct MenuBarPresentation: Equatable {

    /// Matches the reference: green below 60, orange through 85, red above.
    enum Tint: Equatable {
        case calm, caution, critical, unavailable
    }

    struct Window: Equatable, Identifiable {
        let label: String
        let usedPercent: Double
        let resetsAt: Date?
        let approximate: Bool
        let forecast: UsageForecast?

        var id: String { label }

        /// "41%", or "~41%" when the number is inferred rather than reported.
        var percentText: String {
            let rounded = Int(Statistics.roundHalfToEven(usedPercent))
            return approximate ? "~\(rounded)%" : "\(rounded)%"
        }

        func countdown(at now: Date) -> String? {
            guard let resetsAt else { return nil }
            let remaining = resetsAt.timeIntervalSince(now)
            guard remaining > 0 else { return "resetting" }
            return "resets in \(UsageCoordinator.shortDuration(remaining))"
        }
    }

    struct Row: Equatable, Identifiable {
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

    struct Recommendation: Equatable {
        let provider: ProviderID
        let capacityHours: Double
        let approximate: Bool
        let estimated: Bool
        let fallback: ProviderID?
        let fallbackCapacityHours: Double?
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

    init(snapshots: [UsageSnapshot],
         forecasts: [ProviderID: [UsageForecast]] = [:],
         advisor: AdvisorSummary = AdvisorSummary(),
         now: Date = Date()) {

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
                           forecast: windowForecasts.first { $0.label == window.label })
                })
        }

        let live = snapshots.filter(\.hasUsableUsage)
        let worst = live.flatMap(\.windows).map(\.usedPercent).max()
        let unsafeSomewhere = forecasts.values.flatMap { $0 }.contains { $0.state == .unsafe }

        showsWarning = unsafeSomewhere
        if let worst {
            let rounded = Int(Statistics.roundHalfToEven(worst))
            title = "\(rounded)%"
            if unsafeSomewhere || worst > 85 {
                tint = .critical
            } else if worst >= 60 {
                tint = .caution
            } else {
                tint = .calm
            }
            accessibilityLabel = unsafeSomewhere
                ? "LLM Usage, \(rounded) percent used, running out before reset"
                : "LLM Usage, \(rounded) percent used"
        } else {
            // Every provider failed, or none is connected: say nothing rather
            // than imply zero usage.
            title = "—"
            tint = .unavailable
            accessibilityLabel = "LLM Usage, no data"
        }

        // The advisor stays silent until it has learned enough to be useful.
        if let best = advisor.recommended {
            let next = advisor.fallback
            recommendation = Recommendation(
                provider: best.provider, capacityHours: best.capacityHours,
                approximate: best.approximate, estimated: best.estimated,
                fallback: next?.provider, fallbackCapacityHours: next?.capacityHours)
        } else {
            recommendation = nil
        }
        readiness = advisor.taskSizes == nil ? [:] : advisor.recommendedReadiness
        isLearning = advisor.taskSizes == nil
    }
}

extension MenuBarPresentation.Recommendation {
    /// "Use Codex now (≈9h) · fallback Grok (≈6h)"
    var summary: String {
        var text = "Use \(provider.displayName) now (≈\(Self.hours(capacityHours)))\(tag)"
        if let fallback, let hours = fallbackCapacityHours {
            text += " · fallback \(fallback.displayName) (≈\(Self.hours(hours)))"
        }
        return text
    }

    /// Discloses when a figure is inferred rather than measured.
    var tag: String {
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
