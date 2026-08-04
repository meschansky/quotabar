import SwiftUI

/// What the stack costs, and whether each plan earns it.
///
/// Every figure here comes from a price the user typed. Nothing is fetched,
/// and nothing is guessed — which is why so much of this view is about what it
/// declines to show.
struct SubscriptionReportView: View {
    let presentation: SubscriptionReportPresentation
    /// Coaching built on the same evidence; nil before any period completes.
    var value: SubscriptionValuePresentation?

    /// PROVIDER · PLAN · PRICE · UTILISATION · PERIODS · VERDICT
    private let widths: [CGFloat] = [1.3, 1.1, 0.7, 1.6, 0.7, 1.6]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Subscriptions")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(Palette.foreground.color)

                statCards

                if let value { coach(value) }

                if presentation.rows.isEmpty {
                    DashboardCard {
                        Text("No completed billing periods yet.")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.tertiary.color)
                    }
                } else {
                    table
                }

                Text("Prices come only from what you enter in Settings — "
                     + "nothing is fetched or guessed. Verdicts use completed "
                     + "billing periods only.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.faint.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity)
        .background(Palette.background.color)
    }

    // MARK: - Stat cards

    private var statCards: some View {
        HStack(alignment: .top, spacing: 14) {
            statCard(label: "Total spend",
                     value: presentation.totalMonthlyText ?? "—",
                     unit: presentation.totalMonthlyText == nil ? nil : "/mo")
            statCard(label: "Average utilisation",
                     value: presentation.averageUtilisationText ?? "—",
                     unit: nil)
            statCard(label: "Recoverable",
                     value: presentation.recoverableText ?? "—",
                     unit: presentation.recoverableText == nil ? nil : "/mo",
                     tint: Palette.watch)
        }
    }

    private func statCard(label: String, value: String, unit: String?,
                          tint: RGB? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle((tint ?? Palette.faint).color)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 24, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle((tint ?? Palette.foreground).color)
                if let unit {
                    Text(unit)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(tint == nil
                                         ? Palette.tertiary.color
                                         : tint!.color.opacity(0.7))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .background((tint.map { $0.color.opacity(0.08) }
                     ?? Color.white.opacity(Palette.cardFill)),
                    in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(tint.map { $0.color.opacity(0.25) }
                              ?? Color.white.opacity(Palette.cardStroke),
                              lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value)\(unit ?? "")")
    }

    // MARK: - Coaching

    private func coach(_ value: SubscriptionValuePresentation) -> some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Is each plan earning its price?")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.foreground.color)
                    Spacer(minLength: 8)
                    if let learning = value.learningText {
                        Text(learning)
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.faint.color)
                    }
                }

                if let note = value.mixedCurrencyNote {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.watch.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let hint = value.priceHint {
                    Text(hint)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.faint.color)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ForEach(value.rows) { coachRow($0) }

                Text(value.footnote)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.faint.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func coachRow(
        _ row: SubscriptionValuePresentation.Row
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                ProviderMark(provider: row.provider, size: 20, isSelected: true,
                             cornerRadius: 6)
                Text(row.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.foreground.color)
                chip(row.actionChip, tint: row.actionTint, bold: true)
                chip(row.confidenceChip, tint: row.confidenceTint, bold: false)
                Spacer(minLength: 8)
                if let renewal = row.renewalText {
                    Text(renewal)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(Palette.tertiary.color)
                }
            }
            if let saving = row.savingText {
                Text(saving)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Palette.watch.color)
            }
            Text(row.evidence.joined(separator: " "))
                .font(.system(size: 11))
                .foregroundStyle(Palette.faint.color)
                .fixedSize(horizontal: false, vertical: true)

            DisclosureGroup("Why?") {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(row.whyLines, id: \.self) { line in
                        Text(line)
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.tertiary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    SettingsOpener {
                        Text("Edit plan and price")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.accent.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Edit plan and price in Settings")
                }
                .padding(.top, 4)
            }
            .font(.system(size: 11))
            .tint(Palette.accent.color)
            .accessibilityLabel("Why \(row.name) is \(row.actionSentence.lowercased())")
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.accessibilityLabel)
    }

    private func chip(_ text: String, tint: RGB, bold: Bool) -> some View {
        Text(text)
            .font(.system(size: 10, weight: bold ? .bold : .semibold))
            .tracking(bold ? 0.4 : 0)
            .foregroundStyle(tint.color)
            .padding(.vertical, 3)
            .padding(.horizontal, 8)
            .background(tint.color.opacity(0.13),
                        in: RoundedRectangle(cornerRadius: 5))
    }

    // MARK: - Table

    private var table: some View {
        GeometryReader { geometry in
            let columns = columnWidths(in: geometry.size.width)
            VStack(spacing: 0) {
                headerRow(columns)
                ForEach(Array(presentation.rows.enumerated()), id: \.element.id) {
                    index, row in
                    bodyRow(row, columns: columns)
                    if index < presentation.rows.count - 1 {
                        Rectangle()
                            .fill(Color.white.opacity(Palette.rowSeparator))
                            .frame(height: 1)
                    }
                }
            }
        }
        .frame(height: tableHeight)
        .background(Color.white.opacity(Palette.cardFill),
                    in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.white.opacity(Palette.cardStroke),
                              lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var tableHeight: CGFloat {
        36 + CGFloat(presentation.rows.count) * 53
    }

    /// Fractional columns, laid out by hand: `Spacer()`s would let one long
    /// plan name shove every other column out of alignment.
    private func columnWidths(in total: CGFloat) -> [CGFloat] {
        let available = max(0, total - 32 - 12 * CGFloat(widths.count - 1))
        let sum = widths.reduce(0, +)
        return widths.map { available * $0 / sum }
    }

    private func headerRow(_ columns: [CGFloat]) -> some View {
        let titles = ["PROVIDER", "PLAN", "PRICE", "UTILISATION · AVG / PEAK",
                      "PERIODS", "VERDICT"]
        return HStack(spacing: 12) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                Text(title)
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.7)
                    .foregroundStyle(Palette.faint.color)
                    .lineLimit(1)
                    .frame(width: columns[index], alignment: .leading)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.white.opacity(Palette.cardStroke))
                .frame(height: 1)
        }
        .accessibilityHidden(true)
    }

    private func bodyRow(_ row: SubscriptionReportPresentation.Row,
                         columns: [CGFloat]) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                ProviderMark(provider: row.provider, size: 20, isSelected: true,
                             cornerRadius: 6)
                Text(row.provider.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.foreground.color)
            }
            .frame(width: columns[0], alignment: .leading)

            Text(row.planName ?? "—")
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondary.color)
                .lineLimit(1)
                .frame(width: columns[1], alignment: .leading)

            Text(row.priceText ?? "—")
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(Palette.secondary.color)
                .frame(width: columns[2], alignment: .leading)

            utilisation(row).frame(width: columns[3], alignment: .leading)

            Text("\(row.periodCount)")
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(Palette.tertiary.color)
                .frame(width: columns[4], alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(row.verdictChip)
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(row.verdictTint.color)
                    .padding(.vertical, 3)
                    .padding(.horizontal, 8)
                    .background(verdictFill(row),
                                in: RoundedRectangle(cornerRadius: 5))
                Text(row.verdictNote)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.faint.color)
                    .lineLimit(1)
            }
            .frame(width: columns[5], alignment: .leading)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel(row))
    }

    private func verdictFill(
        _ row: SubscriptionReportPresentation.Row
    ) -> Color {
        row.verdict == .unknown
            ? Color.white.opacity(0.07)
            : row.verdictTint.color.opacity(0.13)
    }

    /// Average as a filled bar, peak as a single marker above it: one glyph
    /// answers "typically" and "at worst" without two bars competing.
    private func utilisation(
        _ row: SubscriptionReportPresentation.Row
    ) -> some View {
        HStack(spacing: 8) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.white.opacity(Palette.track))
                        .frame(height: 6)
                    if let average = row.averagePercent {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Palette.tertiary.color.opacity(0.5))
                            .frame(width: geometry.size.width
                                   * CGFloat(min(max(average, 0), 100) / 100),
                                   height: 6)
                    }
                    if let peak = row.peakPercent {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Palette.foreground.color)
                            .frame(width: 2, height: 10)
                            .offset(x: geometry.size.width
                                    * CGFloat(min(max(peak, 0), 100) / 100))
                    }
                }
                .frame(height: 10)
                .frame(maxHeight: .infinity)
            }
            .frame(height: 10)
            Text(row.utilisationText)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Palette.tertiary.color)
                .frame(width: 64, alignment: .leading)
        }
    }

    private func accessibilityLabel(
        _ row: SubscriptionReportPresentation.Row
    ) -> String {
        var parts = [row.provider.displayName]
        if let plan = row.planName { parts.append(plan) }
        if let price = row.priceText { parts.append("\(price) per month") }
        parts.append("utilisation \(row.utilisationText)")
        parts.append("\(row.periodCount) completed periods")
        parts.append("\(row.verdictChip), \(row.verdictNote)")
        return parts.joined(separator: ", ")
    }
}
