import SwiftUI

/// Popover contents for the menu bar extra. Driven purely by inputs.
struct MenuBarView: View {
    let presentation: MenuBarPresentation
    let now: Date
    var isRefreshing: Bool = false
    var lastRefresh: Date?
    var onRefresh: () -> Void = {}
    var onOpenDashboard: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    var onQuit: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if presentation.rows.isEmpty {
                Text("No providers detected")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                footer
            } else {
                headerSection
                if hasHeaderContent {
                    Divider()
                }
                ForEach(presentation.rows) { row in
                    providerBlock(row)
                }
                Divider()
                footer
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    // MARK: - Header

    private var hasHeaderContent: Bool {
        presentation.recommendation != nil
            || (presentation.isLearning && presentation.recommendation == nil)
    }

    @ViewBuilder
    private var headerSection: some View {
        if let recommendation = presentation.recommendation {
            Text(recommendation.summary)
                .font(.callout)
                .fontWeight(.medium)
            if let readinessSummary = presentation.readinessSummary {
                Text(readinessSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if presentation.isLearning {
            Text("Learning your pace…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Provider rows

    @ViewBuilder
    private func providerBlock(_ row: MenuBarPresentation.Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.name)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                if row.status == .stale || row.isUnavailable {
                    Spacer(minLength: 8)
                    Text(row.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if !row.isUnavailable {
                ForEach(row.windows) { window in
                    windowRow(window, providerName: row.name)
                }
            }
        }
    }

    private func windowRow(
        _ window: MenuBarPresentation.Window,
        providerName: String
    ) -> some View {
        let countdown = window.countdown(at: now)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(window.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .leading)
                UsageMeter(
                    percent: window.usedPercent,
                    tint: meterTint(for: window),
                    approximate: window.approximate
                )
                Text(window.percentText)
                    .font(.caption)
                    .monospacedDigit()
                    .frame(width: 48, alignment: .trailing)
            }
            .frame(minHeight: 28)

            if let countdown {
                Text(countdown)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            accessibilityLabel(
                providerName: providerName,
                window: window,
                countdown: countdown
            )
        )
    }

    private func accessibilityLabel(
        providerName: String,
        window: MenuBarPresentation.Window,
        countdown: String?
    ) -> String {
        var parts = [providerName, window.label, window.percentText]
        if let countdown {
            parts.append(countdown)
        }
        return parts.joined(separator: ", ")
    }

    private func meterTint(for window: MenuBarPresentation.Window) -> Color {
        if window.forecast?.state == .unsafe {
            return .red
        }
        if window.usedPercent < 60 {
            return .green
        }
        if window.usedPercent <= 85 {
            return .orange
        }
        return .red
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button("Refresh") {
                    onRefresh()
                }
                .disabled(isRefreshing)
                .accessibilityLabel("Refresh usage")

                Button("Dashboard") {
                    onOpenDashboard()
                }
                .accessibilityLabel("Open dashboard")

                Button("Settings") {
                    onOpenSettings()
                }
                .accessibilityLabel("Open settings")

                Spacer()

                Button("Quit") {
                    onQuit()
                }
                .accessibilityLabel("Quit")
            }
            .buttonStyle(.plain)
            .font(.caption)

            if let lastRefresh, !isRefreshing {
                Text("Updated \(relativeTime(from: lastRefresh))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func relativeTime(from date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
