import SwiftUI

/// Split-view dashboard: an icon rail of providers, the selected one in detail,
/// and the subscription report.
struct DashboardView: View {
    let presentation: MenuBarPresentation
    let report: SubscriptionReportPresentation
    let now: Date
    var seriesProvider: (ProviderID) -> HistorySeries = { _ in
        HistorySeries(samples: [])
    }
    var onOpenSettings: () -> Void = {}

    private enum Selection: Hashable {
        case provider(ProviderID)
        case report
    }

    @State private var selection: Selection = .provider(.claude)

    var body: some View {
        HStack(spacing: 0) {
            rail
            Divider().background(Palette.line.color)
            detailContent
        }
        .frame(minWidth: 760, minHeight: 520)
        .background(Palette.background.color)
        .preferredColorScheme(.dark)
    }

    // MARK: - Rail

    private var rail: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("LLM Usage")
                .font(.headline)
                .foregroundStyle(Palette.foreground.color)
                .padding(.horizontal, 14)
                .padding(.top, 16)
                .padding(.bottom, 10)

            ForEach(presentation.rows) { row in
                railButton(for: row)
            }

            Divider()
                .background(Palette.line.color)
                .padding(.vertical, 10)
                .padding(.horizontal, 10)

            reportButton
            Spacer()
        }
        .frame(width: 210)
        .background(Palette.railBackground.color)
    }

    private func railButton(for row: MenuBarPresentation.Row) -> some View {
        let isSelected = selection == .provider(row.provider)
        return Button {
            selection = .provider(row.provider)
        } label: {
            HStack(spacing: 10) {
                ProviderMark(provider: row.provider, size: 24, isSelected: true)
                Text(row.name)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(Palette.foreground.color)
                Spacer()
                Text(worstPercentText(for: row))
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(Palette.subdued.color)
                Circle()
                    .fill(Palette.statusDot(percent: worstPercent(for: row)).color)
                    .frame(width: 8, height: 8)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(isSelected
                        ? ProviderStyle.brand(row.provider).color.opacity(0.22)
                        : Color.clear)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(isSelected
                          ? ProviderStyle.brand(row.provider).color
                          : Color.clear)
                    .frame(width: 3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .accessibilityLabel("\(row.name), \(worstPercentText(for: row)) used")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var reportButton: some View {
        let isSelected = selection == .report
        return Button {
            selection = .report
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(isSelected
                              ? Palette.accent.color
                              : Palette.line.color)
                    Text("$")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 24, height: 24)
                Text("Subscriptions")
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(Palette.foreground.color)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(isSelected
                        ? Palette.accent.color.opacity(0.2) : Color.clear)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(isSelected ? Palette.accent.color : Color.clear)
                    .frame(width: 3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .accessibilityLabel("Subscriptions report")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: - Detail

    @ViewBuilder
    private var detailContent: some View {
        switch selection {
        case .provider(let id):
            if let row = presentation.rows.first(where: { $0.provider == id }) {
                ProviderDetailView(
                    row: row,
                    now: now,
                    recommendation: presentation.recommendation?.summary,
                    readiness: presentation.readinessSummary,
                    series: seriesProvider(row.provider))
            } else {
                placeholder("No data for this provider yet")
            }
        case .report:
            SubscriptionReportView(presentation: report,
                                   onOpenSettings: onOpenSettings)
        }
    }

    private func placeholder(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text).foregroundStyle(Palette.subdued.color)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .background(Palette.background.color)
    }

    // MARK: - Helpers

    private func worstPercent(for row: MenuBarPresentation.Row) -> Double? {
        row.windows.map(\.usedPercent).max()
    }

    private func worstPercentText(for row: MenuBarPresentation.Row) -> String {
        row.windows.max { $0.usedPercent < $1.usedPercent }?.percentText ?? "—"
    }
}
