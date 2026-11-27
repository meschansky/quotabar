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

    enum CountdownStyle: Equatable, Sendable {
        case popover, dashboard, bare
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

        /// "5-HOUR WINDOW" — the spoken name, not the "5H" abbreviation that
        /// nobody says out loud.
        var cardTitle: String {
            UsageWindow.spokenName(for: label).uppercased()
        }

        /// The detail card's headline figure, tilde included when inferred.
        var bigNumberText: String {
            let rounded = Int(Statistics.roundHalfToEven(usedPercent))
            return approximate ? "~\(rounded)" : "\(rounded)"
        }

        /// The unit repeats the disclosure, because a large number read on its
        /// own is exactly where an estimate gets mistaken for a measurement.
        var unitText: String { approximate ? "% est." : "%" }

        /// "6.5%/h", or nil while there is no measured pace to state.
        var burnText: String? {
            guard !approximate, let rate = forecast?.rate else { return nil }
            return String(format: "%.1f%%/h", rate)
        }

        /// "≤4.1%/h" — the fastest pace that would still last to the reset.
        var safeRateText: String? {
            guard !approximate, let safeRate = forecast?.safeRate else { return nil }
            return String(format: "≤%.1f%%/h", safeRate)
        }

        var hasPace: Bool { burnText != nil }

        func countdown(
            at now: Date,
            style: CountdownStyle = .dashboard
        ) -> String? {
            guard let resetsAt else { return nil }
            let remaining = resetsAt.timeIntervalSince(now)
            guard remaining > 0 else { return "resetting" }
            let duration = UsageCoordinator.shortDuration(remaining)
            return switch style {
            case .popover: "in \(duration)"
            case .dashboard: "resets in \(duration)"
            case .bare: duration
            }
        }

        func accessibilityLabel(provider: ProviderID, now: Date) -> String {
            let amount = approximate
                ? "approximately \(percentText.dropFirst()) used"
                : "\(percentText) used"
            var parts = [provider.displayName,
                         UsageWindow.spokenName(for: label),
                         amount,
                         noteText]
            if let countdown = countdown(at: now, style: .popover) {
                parts.append(countdown)
            }
            if provider == .opendesign, let resetsAt {
                parts.append("resets \(resetsAt.formatted(date: .abbreviated, time: .shortened))")
            }
            return parts.joined(separator: ", ")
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

        var worstWindow: Window? {
            windows.max { $0.usedPercent < $1.usedPercent }
        }

        var worstPercentText: String { worstWindow?.percentText ?? "—" }

        var worstTint: RGB? {
            worstWindow.map {
                Palette.zone(percent: $0.usedPercent, threshold: $0.threshold)
            }
        }

        /// The detail header's pill: the tightest window, in one phrase.
        var pillText: String {
            guard let worst = worstWindow else {
                return detail.isEmpty ? "no usage data yet" : detail
            }
            let suffix = switch worst.forecast?.state {
            case .unsafe: " — runs out early"
            case .tight: " — tight"
            case .safe: " — on pace"
            default: ""
            }
            return "\(worst.label) at \(worst.percentText)\(suffix)"
        }

        var pillTint: RGB {
            guard let worst = worstWindow else { return Palette.unknown }
            if worst.forecast?.state == .unsafe { return Palette.over }
            return Palette.zone(percent: worst.usedPercent,
                                threshold: worst.threshold)
        }

        /// "Measured · updated 1m ago". The first word says how the number was
        /// obtained, so an estimate is never read as a measurement.
        func provenanceText(isRefreshing: Bool,
                            lastRefresh: Date?,
                            now: Date) -> String {
            let provenance = provider.usageProvenance
            let capitalised = provenance.prefix(1).uppercased()
                + provenance.dropFirst()
            return capitalised + " · "
                + UsageCoordinator.refreshStatus(prefix: "updated",
                                                 isRefreshing: isRefreshing,
                                                 lastRefresh: lastRefresh,
                                                 now: now)
        }

        /// What the user can safely do when this provider cannot report.
        /// Sourced from `RecoveryAction` so the popover, the Overview card and
        /// this page never carry three different versions of the same advice.
        var recoveryText: String? {
            RecoveryAction.instruction(
                for: provider,
                state: status == .notConnected ? .notInstalled
                                               : .unavailable(detail))
        }

        /// What the dashboard rail row reads as. A provider that cannot be read
        /// says "no data" rather than a percentage that would imply zero usage.
        var railAccessibilityLabel: String {
            guard let worstWindow else { return "\(name), no data" }
            let amount = worstWindow.approximate
                ? "approximately \(worstPercentText.dropFirst()) used"
                : "\(worstPercentText) used"
            return "\(name), \(amount)"
        }
    }

    struct ReadinessChip: Equatable, Identifiable, Sendable {
        let taskSize: TaskSize
        let readiness: Readiness

        var id: TaskSize { taskSize }

        var mark: String {
            switch readiness {
            case .ready: "✓"
            case .notReady: "✕"
            case .unknown: "?"
            }
        }

        var label: String { "\(taskSize.rawValue) \(mark)" }
    }

    struct EmptyRow: Equatable, Identifiable, Sendable {
        let provider: ProviderID
        let state: ConnectionState
        let hint: String

        var id: ProviderID { provider }

        var statusText: String {
            switch state {
            case .connected: ""
            case .needsLogin: "Needs login"
            case .notInstalled: "Not installed"
            case .unavailable: "Unavailable"
            }
        }

        var statusTint: RGB {
            switch state {
            case .notInstalled, .connected: Palette.tertiary
            case .needsLogin, .unavailable: Palette.watch
            }
        }

        var statusFillOpacity: Double {
            switch state {
            case .notInstalled, .connected: 0.07
            case .needsLogin, .unavailable: 0.13
            }
        }
    }

    struct MenuBarItem: Equatable, Sendable {
        let showsIcon: Bool
        let showsPercent: Bool
        let text: String
        let iconTint: RGB
        let iconOpacity: Double
        let textTint: RGB
        let textOpacity: Double
        let hasCriticalBackground: Bool
        /// True when the colour itself carries the warning, so the item must be
        /// drawn in its own colours. Calm and no-data items are near-white and
        /// would vanish in a light menu bar, so they stay template-rendered and
        /// let macOS pick a colour that contrasts.
        let usesSemanticColour: Bool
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
    let accessibilityLabel: String
    let rows: [Row]
    let recommendation: Recommendation?
    let readiness: [TaskSize: Readiness]
    let isLearning: Bool
    let threshold: Double
    private let enabledProviders: [ProviderID]

    /// Prevents the view from rendering an empty padded advisor shell after
    /// learning completes without a viable recommendation.
    var showsAdvisorCard: Bool { isLearning || recommendation != nil }

    init(snapshots: [UsageSnapshot],
         forecasts: [ProviderID: [UsageForecast]] = [:],
         advisor: AdvisorSummary = AdvisorSummary(),
         threshold: Double = UsageThresholds.warningPercent,
         enabledProviders: Set<ProviderID>
            = Set(ProviderCatalog.usageSupportedIDs),
         now: Date = Date()) {

        self.threshold = threshold
        let orderedProviders = ProviderCatalog.ordered(enabledProviders)
        self.enabledProviders = orderedProviders

        // Providers always appear in the same order, whatever order they
        // finished refreshing in.
        rows = orderedProviders.compactMap { provider in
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

        let live = snapshots.filter {
            enabledProviders.contains($0.provider) && $0.hasUsableUsage
        }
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
        let enabledRanking = advisor.ranked.filter {
            enabledProviders.contains($0.provider)
        }
        if let best = enabledRanking.first {
            let next = enabledRanking.dropFirst().first
            recommendation = Recommendation(
                provider: best.provider, capacityHours: best.capacityHours,
                approximate: best.approximate, estimated: best.estimated,
                fallback: next?.provider, fallbackCapacityHours: next?.capacityHours,
                fallbackApproximate: next?.approximate ?? false,
                fallbackEstimated: next?.estimated ?? false)
        } else {
            recommendation = nil
        }
        readiness = advisor.taskSizes == nil
            ? [:]
            : enabledRanking.first.flatMap { advisor.readiness[$0.provider] } ?? [:]
        isLearning = advisor.taskSizes == nil
    }

    func emptyRows(
        connectionStates: [ProviderID: ConnectionState]
    ) -> [EmptyRow] {
        enabledProviders.compactMap { provider in
            guard let state = connectionStates[provider] else { return nil }
            let snapshot = rows.first(where: { $0.provider == provider })
            if state == .connected {
                guard let snapshot, snapshot.isUnavailable else { return nil }
            }
            let detail = snapshot?.detail ?? ""
            let displayedState: ConnectionState = state == .connected
                ? .unavailable(detail)
                : state
            return EmptyRow(provider: provider, state: displayedState,
                            hint: emptyHint(provider: provider,
                                            state: state,
                                            snapshotDetail: detail))
        }
    }

    func emptyHint(provider: ProviderID,
                   state: ConnectionState,
                   snapshotDetail: String) -> String {
        RecoveryAction.instruction(for: provider, state: state) ?? snapshotDetail
    }

    func menuBarItem(mode: MenuBarDisplayMode) -> MenuBarItem {
        let showsIcon = mode != .percent
        let showsPercent = mode != .icon
        let critical = tint == .critical
        let (iconTint, iconOpacity, textTint, textOpacity): (RGB, Double, RGB, Double) =
            switch tint {
            case .calm:
                (Palette.foreground, 0.9, Palette.foreground, 0.9)
            case .caution:
                (Palette.watch, 1, Palette.watch, 1)
            case .critical:
                (Palette.over, 1, Palette.over, 1)
            case .unavailable:
                (Palette.foreground, 0.4, Palette.tertiary, 1)
            }
        return MenuBarItem(showsIcon: showsIcon,
                           showsPercent: showsPercent,
                           text: title,
                           iconTint: iconTint,
                           iconOpacity: iconOpacity,
                           textTint: textTint,
                           textOpacity: textOpacity,
                           hasCriticalBackground: critical,
                           usesSemanticColour: tint == .caution
                               || tint == .critical)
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

    var popoverReadinessChips: [ReadinessChip] {
        readinessChips.map { ReadinessChip(taskSize: $0.0, readiness: $0.1) }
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
