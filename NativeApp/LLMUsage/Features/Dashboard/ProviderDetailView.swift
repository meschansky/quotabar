import SwiftUI

/// Detail pane for a single provider: windows, notes, and history chart.
struct ProviderDetailView: View {
    let row: MenuBarPresentation.Row
    let now: Date
    var forecastNote: String? = nil
    var recommendation: String? = nil
    var readiness: String? = nil
    var paceNote: String? = nil
    var series: HistorySeries = HistorySeries(samples: [])
    var onOpen: (URL) -> Void = { _ in }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                titleRow

                if row.isUnavailable {
                    unavailableCard
                } else {
                    ForEach(row.windows) { window in
                        windowBlock(window)
                    }

                    if let forecastNote {
                        Text(forecastNote)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if let recommendation {
                        Text(recommendation)
                            .font(.callout)
                    }
                    if let readiness {
                        Text(readiness)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if let paceNote {
                        Text(paceNote)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    Text("History")
                        .font(.headline)
                    HistoryChart(
                        series: series,
                        accessibilityLabel:
                            "\(row.name) usage history"
                    )
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(row.name)
                .font(.title2)
                .bold()
            if !row.detail.isEmpty {
                Text(row.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var unavailableCard: some View {
        Text(row.detail)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.4))
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func windowBlock(
        _ window: MenuBarPresentation.Window
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(window.label)
                .font(.subheadline)
                .fontWeight(.medium)

            HStack(spacing: 10) {
                UsageMeter(
                    percent: window.usedPercent,
                    tint: meterTint(for: window),
                    approximate: window.approximate
                )
                Text(window.percentText)
                    .font(.callout)
                    .monospacedDigit()
                    .frame(width: 48, alignment: .trailing)
            }

            if let countdown = window.countdown(at: now) {
                Text(countdown)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func meterTint(
        for window: MenuBarPresentation.Window
    ) -> Color {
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
}
