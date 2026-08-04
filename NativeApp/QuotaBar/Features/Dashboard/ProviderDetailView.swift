import SwiftUI

/// One provider in full: each window as a large gauge with its forecast, and
/// the history behind it.
///
/// The advice that used to sit here now lives in the popover and the Overview
/// banner: this page answers "how is this provider?", not "where should I work?".
struct ProviderDetailView: View {
    let row: MenuBarPresentation.Row
    let now: Date
    var isRefreshing = false
    var lastRefresh: Date?
    var series = HistorySeries(samples: [])

    @State private var range: HistoryRange = .day

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if row.isUnavailable {
                    unavailableCard
                } else {
                    windowCards
                }
                historyCard
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity)
        .background(Palette.background.color)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            ProviderMark(provider: row.provider, size: 32, isSelected: true,
                         cornerRadius: 9)
            Text(row.name)
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
            statusPill
            Spacer(minLength: 12)
            Text(row.provenanceText(isRefreshing: isRefreshing,
                                    lastRefresh: lastRefresh, now: now))
                .font(.system(size: 11))
                .foregroundStyle(Palette.faint.color)
                .lineLimit(1)
        }
    }

    private var statusPill: some View {
        Text(row.pillText)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(row.pillTint.color)
            .padding(.vertical, 4)
            .padding(.horizontal, 10)
            .background(row.pillTint.color.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel("\(row.name) status: \(row.pillText)")
    }

    // MARK: - Cards

    private var unavailableCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 6) {
                Text(row.detail.isEmpty ? "Not connected" : row.detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.foreground.color)
                if let hint = row.recoveryText {
                    Text(hint)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.tertiary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var windowCards: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(row.windows) { window in
                windowCard(window).frame(maxWidth: .infinity)
            }
        }
    }

    private func windowCard(_ window: MenuBarPresentation.Window) -> some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(window.cardTitle)
                        .font(.system(size: 11, weight: .bold))
                        .tracking(0.77)
                        .foregroundStyle(Palette.faint.color)
                    Spacer(minLength: 8)
                    if let countdown = window.countdown(at: now) {
                        Text(countdown)
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(Palette.tertiary.color)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(window.bigNumberText)
                        .font(.system(size: 38, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.foreground.color)
                    Text(window.unitText)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.tertiary.color)
                }

                CapacityBar(percent: window.usedPercent,
                            projectedPercent: window.projectedPercent,
                            approximate: window.approximate,
                            height: 14,
                            verticalInset: 4,
                            threshold: window.threshold)

                Text(window.noteText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(window.noteTint.color)
                    .fixedSize(horizontal: false, vertical: true)

                if window.hasPace {
                    HStack(spacing: 14) {
                        paceValue("burn", window.burnText)
                        paceValue("safe", window.safeRateText)
                    }
                    .padding(.top, -4)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(window.accessibilityLabel(provider: row.provider,
                                                      now: now))
    }

    @ViewBuilder
    private func paceValue(_ label: String, _ value: String?) -> some View {
        if let value {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.faint.color)
                Text(value)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(Palette.tertiary.color)
            }
        }
    }

    private var historyCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("History")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.foreground.color)
                    Spacer(minLength: 10)
                    if let peakText = series.within(range, now: now).peakText {
                        Text(peakText)
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(Palette.faint.color)
                    }
                    rangePicker
                }
                HistoryChart(series: series, range: range, now: now,
                             accessibilityLabel: "\(row.name) usage history")
            }
        }
    }

    private var rangePicker: some View {
        HStack(spacing: 3) {
            ForEach(HistoryRange.allCases) { option in
                let isSelected = range == option
                Button { range = option } label: {
                    Text(option.label)
                        .font(.system(size: 11,
                                      weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected
                                         ? Palette.foreground.color
                                         : Palette.tertiary.color)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 10)
                        .background(isSelected
                                    ? Color.white.opacity(0.12) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show \(option.label)")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(Color.white.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 7))
    }
}
