import SwiftUI

/// One provider in full: its windows as large gauges, what the advisor makes of
/// them, and the history behind it.
struct ProviderDetailView: View {
    let row: MenuBarPresentation.Row
    let now: Date
    var recommendation: String?
    var readiness: String?
    var paceNote: String?
    var series = HistorySeries(samples: [])

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if row.isUnavailable {
                    unavailableCard
                } else {
                    windowCards
                    if recommendation != nil || readiness != nil || paceNote != nil {
                        advisorCard
                    }
                }
                historyCard
            }
            .padding(22)
        }
        .frame(maxWidth: .infinity)
        .background(Palette.background.color)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            ProviderMark(provider: row.provider, size: 34, isSelected: true)
            Text(row.name)
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
            statusPill
            Spacer()
        }
    }

    /// Mirrors the control panel's pill: the tightest window, in one phrase.
    private var statusPill: some View {
        Text(pillText)
            .font(.callout.weight(.semibold))
            .foregroundStyle(pillTint.color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(pillTint.color.opacity(0.16))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel("\(row.name) status: \(pillText)")
    }

    private var worstWindow: MenuBarPresentation.Window? {
        row.windows.max { $0.usedPercent < $1.usedPercent }
    }

    private var pillText: String {
        guard let worst = worstWindow else {
            return row.detail.isEmpty ? "no usage data yet" : row.detail
        }
        let suffix = switch worst.forecast?.state {
        case .unsafe: " — runs out early"
        case .tight: " — tight"
        case .safe: " — on pace"
        default: ""
        }
        return "\(worst.label) at \(worst.percentText)\(suffix)"
    }

    private var pillTint: RGB {
        if worstWindow?.forecast?.state == .unsafe { return Palette.over }
        return Palette.statusDot(percent: worstWindow?.usedPercent)
    }

    // MARK: - Cards

    private var unavailableCard: some View {
        card {
            VStack(alignment: .leading, spacing: 6) {
                Text(row.detail.isEmpty ? "Not connected" : row.detail)
                    .font(.callout)
                    .foregroundStyle(Palette.foreground.color)
                if let hint = RecoveryAction.instruction(
                    for: row.provider,
                    state: row.status == .notConnected
                        ? .notInstalled : .unavailable(row.detail)) {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(Palette.subdued.color)
                }
            }
        }
    }

    private var windowCards: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(row.windows) { window in
                windowCard(window)
            }
        }
    }

    private func windowCard(_ window: MenuBarPresentation.Window) -> some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(window.label.uppercased() + " WINDOW")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.subdued.color)
                    Spacer()
                    if let countdown = window.countdown(at: now) {
                        Text(countdown)
                            .font(.caption)
                            .foregroundStyle(Palette.subdued.color)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(Int(Statistics.roundHalfToEven(window.usedPercent)))")
                        .font(.system(size: 44, weight: .bold))
                        .foregroundStyle(Palette.foreground.color)
                    Text(window.approximate ? "% approx" : "%")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(Palette.subdued.color)
                }

                CapacityBar(percent: window.usedPercent,
                            projectedPercent: window.projectedPercent,
                            approximate: window.approximate,
                            height: 14,
                            verticalInset: 4,
                            threshold: window.threshold)

                if let forecast = window.forecast {
                    Text(headline(for: forecast))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Palette.foreground.color)
                    if let pace = paceLine(for: forecast) {
                        Text(pace)
                            .font(.caption)
                            .foregroundStyle(Palette.subdued.color)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.name) \(window.label) window, "
                            + "\(window.percentText) used"
                            + (window.countdown(at: now).map { ", \($0)" } ?? ""))
    }

    private var advisorCard: some View {
        card(tint: Palette.accent) {
            VStack(alignment: .leading, spacing: 6) {
                if let recommendation {
                    Text(recommendation)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Palette.accent.color)
                }
                HStack(spacing: 8) {
                    if let readiness { Text(readiness) }
                    if readiness != nil && paceNote != nil { Text("·") }
                    if let paceNote { Text(paceNote) }
                }
                .font(.caption)
                .foregroundStyle(Palette.subdued.color)
            }
        }
    }

    private var historyCard: some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                Text("History")
                    .font(.headline)
                    .foregroundStyle(Palette.foreground.color)
                HistoryChart(series: series,
                             accessibilityLabel: "\(row.name) usage history")
            }
        }
    }

    // MARK: - Wording

    private func headline(for forecast: UsageForecast) -> String {
        switch forecast.state {
        case .gathering:
            "gathering data…"
        case .safe:
            forecast.sparePercent.map {
                "lasts to reset with \(Int(Statistics.roundHalfToEven($0)))% spare"
            } ?? "on pace"
        case .unsafe, .tight:
            forecast.emptyIn.map {
                "empty in ~\(UsageCoordinator.shortDuration($0))"
            } ?? "on pace"
        }
    }

    private func paceLine(for forecast: UsageForecast) -> String? {
        guard let rate = forecast.rate else { return nil }
        var text = rate < ForecastEngine.idleRate
            ? "no meaningful burn"
            : String(format: "%.1f%%/h now", rate)
        if let safe = forecast.safeRate {
            text += String(format: " · safe ≤%.1f%%/h", safe)
        }
        return text
    }

    private func card<Content: View>(
        tint: RGB? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background((tint ?? Palette.card).color.opacity(tint == nil ? 1 : 0.14))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Palette.line.color, lineWidth: 1))
    }
}
