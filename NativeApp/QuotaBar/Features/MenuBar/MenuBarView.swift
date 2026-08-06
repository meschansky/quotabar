import SwiftUI

/// Popover contents for the menu bar extra. Driven purely by inputs.
struct MenuBarView: View {
    let presentation: MenuBarPresentation
    let now: Date
    var connectionStates: [ProviderID: ConnectionState] = [:]
    var isRefreshing: Bool = false
    var lastRefresh: Date?
    /// Proactive Continuity suggestion when Continuity Mode is on and at risk.
    var continuitySuggestion: ContinuitySuggestion?
    /// A live spike worth interrupting the popover for. Only ever set while an
    /// event is active or cooling: the quiet states belong on the provider
    /// page, not here.
    var spikeGuard: SpikeGuardPresentation?
    var onRefresh: () -> Void = {}
    var onOpenDashboard: () -> Void = {}
    var onPrepareContinuity: () -> Void = {}
    var onSpikeGuardAction: (SpikeGuardUserAction) -> Void = { _ in }
    var onSpikeGuardViewProvider: () -> Void = {}
    var onSpikeGuardCopy: () -> Void = {}
    var onQuit: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if hasUsage {
                if presentation.showsAdvisorCard {
                    advisorCard
                }
                if let continuitySuggestion {
                    ContinuityCard(suggestion: continuitySuggestion,
                                   onPrepare: onPrepareContinuity)
                }
                if let spikeGuard, Self.showsInPopover(spikeGuard.state) {
                    SpikeGuardView(
                        presentation: spikeGuard,
                        style: .compact,
                        onExpected: { onSpikeGuardAction(.expected) },
                        onRemind: { onSpikeGuardAction(.remind) },
                        onSilence: { onSpikeGuardAction(.silenceUntilReset) },
                        onViewProvider: onSpikeGuardViewProvider,
                        onCopyGuidance: onSpikeGuardCopy)
                }
                providerList
                footer(prefix: "Updated")
            } else {
                emptyState
            }
        }
        .padding(14)
        .frame(width: 364)
        // Tinted over the material rather than instead of it: the blur keeps
        // the popover feeling attached to the menu bar, the tint keeps the
        // zone colours reading the same here as everywhere else.
        .background(Palette.popover.color.opacity(0.92))
        .background(.regularMaterial)
    }

    private var hasUsage: Bool {
        presentation.rows.contains { !$0.windows.isEmpty }
    }

    /// The popover is a glance, not a dashboard: only a live event earns space
    /// here. Warming up, watching and unavailable are stated on the provider
    /// page, where someone went looking for them.
    static func showsInPopover(_ state: SpikeGuardPresentation.State) -> Bool {
        state == .active || state == .cooldown
    }

    // MARK: - Advisor

    private var advisorCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if presentation.isLearning {
                Text("Learning your pace…")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.tertiary.color)
            } else if let recommendation = presentation.recommendation {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(recommendation.headline)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.foreground.color)
                    Text(recommendation.capacityChip)
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.accent.color)
                        .padding(.vertical, 2)
                        .padding(.horizontal, 7)
                        .background(Palette.accent.color.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 5))
                }
                if let fallback = recommendation.fallbackLine {
                    Text(fallback)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.tertiary.color)
                }
                HStack(spacing: 6) {
                    ForEach(presentation.popoverReadinessChips) { chip in
                        readinessChip(chip)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 11)
        .padding(.horizontal, 12)
        .background(Palette.accent.color.opacity(0.09),
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Palette.accent.color.opacity(0.22), lineWidth: 1)
        }
    }

    private func readinessChip(
        _ chip: MenuBarPresentation.ReadinessChip
    ) -> some View {
        let tint: RGB = switch chip.readiness {
        case .ready: Palette.accent
        case .notReady: Palette.over
        case .unknown: Palette.tertiary
        }
        let fill: Color = switch chip.readiness {
        case .ready: Palette.accent.color.opacity(0.12)
        case .notReady: Palette.over.color.opacity(0.12)
        case .unknown: Color.white.opacity(0.07)
        }
        return Text(chip.label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint.color)
            .padding(.vertical, 3)
            .padding(.horizontal, 8)
            .background(fill, in: RoundedRectangle(cornerRadius: 5))
    }

    // MARK: - Provider rows

    private var providerList: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(presentation.rows.enumerated()), id: \.element.id) {
                index, row in
                providerBlock(row)
                if index < presentation.rows.count - 1 {
                    hairline.padding(.top, 4)
                }
            }
        }
    }

    private func providerBlock(_ row: MenuBarPresentation.Row) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                ProviderMark(provider: row.provider, size: 20, isSelected: true,
                             cornerRadius: 6)
                Text(row.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.foreground.color)
                Spacer(minLength: 8)
                Text(row.worstPercentText)
                    .font(.system(size: 13, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle((row.worstTint ?? Palette.tertiary).color)
            }

            ForEach(row.windows) { window in
                windowRow(window, provider: row.provider)
            }
        }
    }

    private func windowRow(
        _ window: MenuBarPresentation.Window,
        provider: ProviderID
    ) -> some View {
        let countdown = window.countdown(at: now, style: .popover)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(window.label)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.tertiary.color)
                    .frame(width: 34, alignment: .leading)
                CapacityBar(percent: window.usedPercent,
                            projectedPercent: window.projectedPercent,
                            approximate: window.approximate,
                            threshold: window.threshold)
                Text(window.percentText)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Palette.foreground.color)
                    .frame(width: 38, alignment: .trailing)
                Text(countdown ?? "")
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(Palette.tertiary.color)
                    .frame(width: 52, alignment: .trailing)
            }
            Text(window.noteText)
                .font(.system(size: 10.5))
                .foregroundStyle(window.noteTint.color)
        }
        .padding(.leading, 28)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(window.accessibilityLabel(provider: provider, now: now))
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("No usage data yet")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.foreground.color)
            Text("QuotaBar reads what your CLIs already keep — nothing to paste.")
                .font(.system(size: 11))
                .foregroundStyle(Palette.tertiary.color)
                // Wrap rather than truncate: this sentence is the reassurance
                // that the app needs no credentials pasted into it, and it read
                // "nothing to pas…" in a user's screenshot.
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, -6)
            hairline
            ForEach(presentation.emptyRows(connectionStates: connectionStates)) { row in
                emptyProviderRow(row)
            }
            hairline
            footer(prefix: "Checked")
        }
    }

    private func emptyProviderRow(
        _ row: MenuBarPresentation.EmptyRow
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            ProviderMark(provider: row.provider, size: 20, isSelected: true,
                         cornerRadius: 6)
                .opacity(0.55)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.provider.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.foreground.color)
                // The hint is the only instruction a stuck user gets here;
                // truncating it mid-sentence loses the command it names.
                Text(row.hint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.faint.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Text(row.statusText)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(row.statusTint.color)
                .padding(.vertical, 3)
                .padding(.horizontal, 8)
                .background(statusFill(row),
                            in: RoundedRectangle(cornerRadius: 5))
        }
    }

    private func statusFill(_ row: MenuBarPresentation.EmptyRow) -> Color {
        switch row.state {
        case .notInstalled, .connected:
            Color.white.opacity(row.statusFillOpacity)
        case .needsLogin, .unavailable:
            Palette.watch.color.opacity(row.statusFillOpacity)
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.white.opacity(Palette.hairline))
            .frame(height: 1)
    }

    // MARK: - Footer

    /// One footer for both states, differing only in the word before the
    /// timestamp.
    ///
    /// The empty state previously offered Refresh and Quit alone, on the
    /// reasoning that a dashboard with no data is not worth opening. That is
    /// backwards: someone with no data is exactly the person who needs the
    /// setup instructions, and hiding Dashboard and Settings left a new user
    /// with nowhere to go but Quit. A real user reported precisely that.
    ///
    /// Kept as a single function rather than two that happen to match, because
    /// two footers is what allowed them to drift apart in the first place.
    private func footer(prefix: String) -> some View {
        HStack(spacing: 14) {
            refreshStatus(prefix: prefix)
            Spacer(minLength: 0)
            refreshButton
            Button("Dashboard", action: onOpenDashboard)
                .accessibilityLabel("Open dashboard")
            SettingsOpener { Text("Settings") }
                .accessibilityLabel("Open settings")
            quitButton
        }
        .buttonStyle(.plain)
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Palette.secondary.color)
    }

    private func refreshStatus(prefix: String) -> some View {
        Text(UsageCoordinator.refreshStatus(prefix: prefix,
                                            isRefreshing: isRefreshing,
                                            lastRefresh: lastRefresh, now: now))
            .font(.system(size: 10))
            .foregroundStyle(Palette.faint.color)
            .lineLimit(1)
    }

    private var refreshButton: some View {
        Button("Refresh", action: onRefresh)
            .disabled(isRefreshing)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Palette.secondary.color)
            .accessibilityLabel("Refresh usage")
    }

    private var quitButton: some View {
        Button("Quit", action: onQuit)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Palette.faint.color)
            .accessibilityLabel("Quit")
    }
}
