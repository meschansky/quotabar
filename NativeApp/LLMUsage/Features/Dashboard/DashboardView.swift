import SwiftUI

/// Split-view dashboard: provider list, detail, and subscription report.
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

    @State private var selection: Selection? = .provider(.claude)

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(presentation.rows) { row in
                    HStack {
                        Text(row.name)
                        Spacer()
                        Text(worstPercentText(for: row))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .tag(Selection.provider(row.provider))
                }

                Section {
                    Text("Subscriptions")
                        .tag(Selection.report)
                }
            }
            .navigationTitle("LLM Usage")
        } detail: {
            detailContent
        }
        .frame(minWidth: 760, minHeight: 520)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selection {
        case .provider(let id):
            if let row = presentation.rows.first(where: {
                $0.provider == id
            }) {
                ProviderDetailView(
                    row: row,
                    now: now,
                    series: seriesProvider(row.provider)
                )
            } else {
                Text("Select a provider")
                    .foregroundStyle(.secondary)
            }
        case .report:
            SubscriptionReportView(
                presentation: report,
                onOpenSettings: onOpenSettings
            )
        case nil:
            Text("Select a provider")
                .foregroundStyle(.secondary)
        }
    }

    private func worstPercentText(
        for row: MenuBarPresentation.Row
    ) -> String {
        guard let worst = row.windows.max(by: {
            $0.usedPercent < $1.usedPercent
        }) else {
            return "—"
        }
        return worst.percentText
    }
}
