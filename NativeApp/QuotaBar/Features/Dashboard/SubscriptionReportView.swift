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

    /// PROVIDER · PLAN · PRICE · UTILISATION · HISTORY · VERDICT
    private let widths: [CGFloat] = [1.3, 0.85, 0.7, 1.6, 1.0, 1.3]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header

                statCards

                if presentation.rows.isEmpty {
                    DashboardCard {
                        Text("No completed billing periods yet.")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.tertiary.color)
                    }
                } else {
                    table
                }

                if let value { coach(value) }

                Text("Prices come only from what you enter in Settings — "
                     + "nothing is fetched or guessed. QuotaBar never cancels "
                     + "anything for you.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.faint.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 1120)
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
        .background(Palette.background.color)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("Subscriptions")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
                .accessibilityAddTraits(.isHeader)
            Text("Verdicts use completed billing periods only.")
                .font(.system(size: 11))
                .foregroundStyle(Palette.faint.color)
            Spacer(minLength: 8)
            SettingsOpener {
                Text("Edit plans and prices")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.accent.color)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit plans and prices in Settings")
        }
    }

    // MARK: - Stat cards

    private var statCards: some View {
        HStack(alignment: .top, spacing: 12) {
            statCard(label: "TOTAL SPEND",
                     value: presentation.totalMonthlyText ?? "—",
                     unit: presentation.totalMonthlyText == nil ? nil : "/mo",
                     sub: presentation.annualText)
            statCard(label: "AVG UTILISATION",
                     value: presentation.averageUtilisationText ?? "—",
                     unit: nil,
                     sub: presentation.averageUtilisationBasis)
            statCard(label: "EFFECTIVE $/USED %",
                     value: presentation.effectiveCostText ?? "—",
                     unit: nil,
                     sub: presentation.effectiveCostText == nil
                         ? "needs a price and a measured period"
                         : "per utilised point /mo")
            statCard(label: "RECOVERABLE",
                     value: presentation.recoverableText ?? "—",
                     unit: presentation.recoverableText == nil ? nil : "/mo",
                     sub: recoverableSub,
                     tint: Palette.watch)
        }
    }

    private var recoverableSub: String? {
        guard let annual = presentation.recoverableAnnualText else {
            return presentation.recoverableText == nil
                ? "nothing to recover" : nil
        }
        return annual + (presentation.recoverableNote.map { " — \($0)" } ?? "")
    }

    private func statCard(label: String, value: String, unit: String?,
                          sub: String?, tint: RGB? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle((tint ?? Palette.faint).color)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value)
                    .font(.system(size: 22, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle((tint ?? Palette.foreground).color)
                    .lineLimit(1)
                if let unit {
                    Text(unit)
                        .font(.system(size: 11))
                        .foregroundStyle(tint == nil
                                         ? Palette.tertiary.color
                                         : tint!.color.opacity(0.7))
                }
            }
            if let sub {
                Text(sub)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(tint == nil
                                     ? Palette.tertiary.color
                                     : tint!.color.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .background((tint.map { $0.color.opacity(0.08) }
                     ?? Color.white.opacity(Palette.cardFill)),
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(tint.map { $0.color.opacity(0.25) }
                              ?? Color.white.opacity(Palette.cardStroke),
                              lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([label.lowercased(), value + (unit ?? ""), sub]
            .compactMap { $0 }.joined(separator: ", "))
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
                tableTitle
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

    /// The column grid needs a `GeometryReader`, which needs a height stated
    /// up front: title bar, header row, then one row per plan.
    private var tableHeight: CGFloat {
        40 + 34 + CGFloat(presentation.rows.count) * 58
    }

    /// Fractional columns, laid out by hand: `Spacer()`s would let one long
    /// plan name shove every other column out of alignment.
    private func columnWidths(in total: CGFloat) -> [CGFloat] {
        let available = max(0, total - 32 - 12 * CGFloat(widths.count - 1))
        let sum = widths.reduce(0, +)
        return widths.map { available * $0 / sum }
    }

    private var tableTitle: some View {
        HStack(spacing: 8) {
            Text("Plans")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
            Spacer(minLength: 8)
            Text("HISTORY = PEAK PER PERIOD")
                .font(.system(size: 10, weight: .bold))
                .tracking(0.7)
                .foregroundStyle(Palette.faint.color)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.white.opacity(Palette.cardStroke))
                .frame(height: 1)
        }
        .accessibilityAddTraits(.isHeader)
    }

    private func headerRow(_ columns: [CGFloat]) -> some View {
        let titles = ["PROVIDER", "PLAN", "PRICE", "UTILISATION · AVG / PEAK",
                      "HISTORY", "VERDICT"]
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

            periodHistory(row).frame(width: columns[4], alignment: .leading)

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

    /// One bar per completed billing period, oldest first, in the provider's
    /// brand colour. An unmeasured provider draws nothing rather than a row of
    /// flat bars that would read as measured quiet periods.
    @ViewBuilder
    private func periodHistory(
        _ row: SubscriptionReportPresentation.Row
    ) -> some View {
        if row.periodPeaks.isEmpty {
            Text("—")
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(Palette.tertiary.color)
        } else {
            let peaks = row.periodPeaks.suffix(8)
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(peaks.enumerated()), id: \.offset) { _, peak in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(ProviderStyle.brand(row.provider).color
                            .opacity(0.75))
                        .frame(width: 9,
                               height: max(2, 22 * min(max(peak, 0), 100) / 100))
                }
            }
            .frame(height: 22, alignment: .bottom)
            .accessibilityHidden(true)
        }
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
