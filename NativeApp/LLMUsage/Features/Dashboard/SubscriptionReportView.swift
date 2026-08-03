import SwiftUI

/// Scrollable list of subscription verdicts for each provider.
struct SubscriptionReportView: View {
    let presentation: SubscriptionReportPresentation

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Subscriptions")
                    .font(.title2)
                    .bold()

                if presentation.rows.isEmpty {
                    Text("No completed billing periods yet.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(presentation.rows) { row in
                        rowCard(row)
                    }
                }

                if let priceHint = presentation.priceHint {
                    HStack(alignment: .firstTextBaseline) {
                        Text(priceHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        SettingsOpener {
                            Text("Open Settings")
                        }
                        .buttonStyle(.link)
                        .accessibilityLabel("Open Settings")
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func rowCard(
        _ row: SubscriptionReportPresentation.Row
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(row.provider.displayName)
                .font(.headline)
            Text(row.label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(
                "peak \(row.peakText) · average \(row.averageText)"
                    + " · \(row.periodCount) periods"
            )
            .font(.callout)
            Text(row.verdictText)
                .font(.callout)
                .foregroundStyle(color(for: row.verdict))
            if let planText = row.planText {
                Text(planText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let savingText = row.savingText {
                Text(savingText)
                    .font(.callout)
                    .foregroundStyle(.green)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private func color(for verdict: SubscriptionVerdict) -> Color {
        switch verdict {
        case .cancel, .downgrade:
            return .orange
        case .upgrade:
            return .red
        case .keep:
            return .green
        case .unknown:
            return .secondary
        }
    }
}
