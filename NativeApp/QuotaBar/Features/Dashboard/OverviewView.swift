import SwiftUI

/// The dashboard's home page: the four figures that decide the day, where to
/// work now, every provider in one table, what resets next, and what the whole
/// stack costs.
///
/// Every string, colour and ordering decision arrives already made in
/// `OverviewPresentation`; this file only lays them out.
struct OverviewView: View {
    let presentation: OverviewPresentation
    /// Nil until the daily plan can be computed, so the card is absent rather
    /// than showing a goal against no capacity.
    var todayPlan: TodayPlanPresentation?
    var currentGoalHours: Double = DailyGoalLimits.fallbackHours
    var onSelectProvider: (ProviderID) -> Void = { _ in }
    var onOpenReport: () -> Void = {}
    var onPlanTask: () -> Void = {}
    var onAdjustGoal: (Double) -> Void = { _ in }
    /// Twenty-four hours of readings per provider, for the trend column.
    var seriesProvider: (ProviderID) -> HistorySeries = { _ in
        HistorySeries(samples: [])
    }

    private let kpiColumns = Array(repeating: GridItem(.flexible(), spacing: 12),
                                   count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                setupCard
                LazyVGrid(columns: kpiColumns, spacing: 12) {
                    ForEach(presentation.kpis) { kpiCard($0) }
                }
                adviceRow
                providerTable
                bottomRow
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

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("Overview")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
                .accessibilityAddTraits(.isHeader)
            Text(presentation.dateText)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Palette.faint.color)
            Spacer(minLength: 8)
            Text(presentation.thresholdText)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Palette.faint.color)
                .fixedSize()
        }
    }

    // MARK: - Setup

    /// Present only while a provider still needs signing in or installing. Once
    /// every enabled provider reports usage this is absent entirely — a signed
    /// in user never sees login instructions.
    @ViewBuilder
    private var setupCard: some View {
        let rows = presentation.setupRows
        if !rows.isEmpty {
            DashboardCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text(rows.count == 1
                         ? "ONE PROVIDER STILL NEEDS YOU"
                         : "\(rows.count) PROVIDERS STILL NEED YOU")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(Palette.watch.color)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(rows) { setupRow($0) }
                }
            }
        }
    }

    private func setupRow(_ row: OverviewPresentation.ProviderRow) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ProviderMark(provider: row.provider, size: 22, isSelected: true,
                         cornerRadius: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.provider.displayName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.foreground.color)
                Text(row.shortNote)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.tertiary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let entry = ProviderCatalog.entry(for: row.provider) {
                Link(destination: entry.documentationURL) {
                    Text("How to sign in")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Palette.systemBlue.color)
                .accessibilityLabel("How to sign in to \(row.provider.displayName)")
            }
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: - KPIs

    private func kpiCard(_ kpi: OverviewPresentation.KPI) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(kpi.label)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(Palette.faint.color)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(kpi.value)
                    .font(.system(size: 22, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(kpi.tint.color)
                    .lineLimit(1)
                if let unit = kpi.unit {
                    Text(unit)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.tertiary.color)
                        .lineLimit(1)
                }
            }
            if let sub = kpi.sub {
                Text(sub)
                    .font(.system(size: 11))
                    .foregroundStyle(kpi.subTint.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .background(Color.white.opacity(Palette.cardFill),
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.white.opacity(Palette.cardStroke),
                              lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kpi.accessibilityLabel)
    }

    // MARK: - Recommendation and today's plan

    private var adviceRow: some View {
        HStack(alignment: .top, spacing: 12) {
            banner
                .frame(maxWidth: .infinity)
            if let todayPlan {
                // Capped rather than proportional: at a wide window the banner
                // takes the extra space it needs for a long forecast sentence,
                // and at the minimum window the two simply split evenly.
                TodayPlanCard(presentation: todayPlan,
                              onAdjustGoal: onAdjustGoal,
                              currentGoalHours: currentGoalHours)
                    .frame(maxWidth: 400)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var banner: some View {
        if let banner = presentation.banner {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Text("RECOMMENDED NOW")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(Palette.accent.color)
                    Spacer(minLength: 8)
                    HStack(spacing: 5) {
                        ForEach(banner.readinessChips) { readinessChip($0) }
                    }
                }
                HStack(alignment: .center, spacing: 12) {
                    ProviderMark(provider: banner.provider, size: 34,
                                 isSelected: true, cornerRadius: 9)
                    Text(banner.headline)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(Palette.foreground.color)
                        .fixedSize()
                    Text(banner.capacityChip)
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.accent.color)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 9)
                        .background(Palette.accent.color.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 5))
                }
                if let detail = banner.detailText {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.tertiary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 14) {
                    Button(action: onPlanTask) {
                        Text("Plan a task")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.background.color)
                            .padding(.vertical, 6)
                            .padding(.horizontal, 14)
                            .background(Palette.accent.color,
                                        in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Plan a task")

                    Button("Review subscriptions →", action: onOpenReport)
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.accent.color)
                        .accessibilityLabel("Review subscriptions")
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(accentGradient, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Palette.accent.color.opacity(0.22),
                                  lineWidth: 1)
            }
        } else if let learning = presentation.learningText {
            Text(learning)
                .font(.system(size: 12))
                .foregroundStyle(Palette.tertiary.color)
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(accentGradient, in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Palette.accent.color.opacity(0.22),
                                      lineWidth: 1)
                }
        }
    }

    private var accentGradient: LinearGradient {
        LinearGradient(colors: [Palette.accent.color.opacity(0.10),
                                Palette.accent.color.opacity(0.05)],
                       startPoint: .top, endPoint: .bottom)
    }

    private func readinessChip(
        _ chip: OverviewPresentation.ReadinessChip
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
        let mark = switch chip.readiness {
        case .ready: "✓"
        case .notReady: "✕"
        case .unknown: "?"
        }
        return Text("\(chip.taskSize.rawValue) \(mark)")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint.color)
            .padding(.vertical, 3)
            .padding(.horizontal, 9)
            .background(fill, in: RoundedRectangle(cornerRadius: 5))
            .fixedSize()
    }

    // MARK: - Provider table

    /// PROVIDER · WINDOWS · BURN RATE · TREND · NEXT RESET
    private enum Column {
        static let provider: CGFloat = 150
        static let burn: CGFloat = 92
        static let trend: CGFloat = 110
        static let reset: CGFloat = 96
        static let gap: CGFloat = 16
    }

    private var providerTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Providers")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.foreground.color)
                Spacer(minLength: 8)
                Text("LAST 24H")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.7)
                    .foregroundStyle(Palette.faint.color)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 18)
            .overlay(alignment: .bottom) { hairline(Palette.cardStroke) }
            .accessibilityAddTraits(.isHeader)

            tableHeader
            ForEach(presentation.providerRows) { row in
                providerRow(row)
                    .overlay(alignment: .bottom) {
                        hairline(Palette.rowSeparator)
                    }
            }
        }
        .background(Color.white.opacity(Palette.cardFill),
                    in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.white.opacity(Palette.cardStroke),
                              lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var tableHeader: some View {
        HStack(spacing: Column.gap) {
            columnTitle("PROVIDER", width: Column.provider)
            columnTitle("WINDOWS", width: nil)
            columnTitle("BURN RATE", width: Column.burn)
            columnTitle("TREND", width: Column.trend)
            columnTitle("NEXT RESET", width: Column.reset, alignment: .trailing)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 18)
        .overlay(alignment: .bottom) { hairline(Palette.rowSeparator) }
        .accessibilityHidden(true)
    }

    private func columnTitle(_ text: String, width: CGFloat?,
                             alignment: Alignment = .leading) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .tracking(0.7)
            .foregroundStyle(Palette.faint.color)
            .lineLimit(1)
            .frame(width: width, alignment: alignment)
            .frame(maxWidth: width == nil ? .infinity : nil,
                   alignment: alignment)
    }

    private func providerRow(
        _ row: OverviewPresentation.ProviderRow
    ) -> some View {
        Button { onSelectProvider(row.provider) } label: {
            HStack(spacing: Column.gap) {
                HStack(spacing: 9) {
                    ProviderMark(provider: row.provider, size: 24,
                                 isSelected: true, cornerRadius: 7)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.provider.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.foreground.color)
                        Text(row.shortNote)
                            .font(.system(size: 10))
                            .foregroundStyle(row.shortNoteTint.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                }
                .frame(width: Column.provider, alignment: .leading)

                windowsCell(row)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(row.burnText)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Palette.secondary.color)
                    .frame(width: Column.burn, alignment: .leading)

                Sparkline(series: seriesProvider(row.provider),
                          tint: row.worstTint ?? Palette.unknown)
                    .frame(width: Column.trend, height: 28)

                VStack(alignment: .trailing, spacing: 1) {
                    Text(row.resetInText ?? "—")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.foreground.color)
                    if let at = row.resetAtText {
                        Text(at)
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundStyle(Palette.faint.color)
                    }
                }
                .frame(width: Column.reset, alignment: .trailing)
            }
            .padding(.vertical, 13)
            .padding(.horizontal, 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverRowButtonStyle())
        .accessibilityLabel(row.accessibilityLabel)
    }

    @ViewBuilder
    private func windowsCell(
        _ row: OverviewPresentation.ProviderRow
    ) -> some View {
        if row.windows.isEmpty {
            // "—" is not "0%": a provider that cannot be read draws no bar.
            Text("—")
                .font(.system(size: 12))
                .foregroundStyle(Palette.tertiary.color)
        } else {
            VStack(spacing: 6) {
                ForEach(row.windows) { window in
                    HStack(spacing: 8) {
                        Text(window.label)
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundStyle(Palette.faint.color)
                            .frame(width: 34, alignment: .leading)
                        CapacityBar(percent: window.usedPercent,
                                    projectedPercent: window.projectedPercent,
                                    height: 8, verticalInset: 1,
                                    threshold: window.threshold)
                        Text(window.percentText)
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(window.tint.color)
                            .frame(width: 38, alignment: .trailing)
                    }
                }
            }
        }
    }

    private func hairline(_ opacity: Double) -> some View {
        Rectangle()
            .fill(Color.white.opacity(opacity))
            .frame(height: 1)
    }

    // MARK: - Next resets and spend

    private var bottomRow: some View {
        HStack(alignment: .top, spacing: 12) {
            resetsCard.frame(maxWidth: .infinity)
            spendCard.frame(maxWidth: .infinity)
        }
    }

    private var resetsCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 0) {
                Text("Next resets")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.foreground.color)
                    .padding(.bottom, 10)
                if presentation.resets.isEmpty {
                    Text("No scheduled resets to show.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.tertiary.color)
                } else {
                    ForEach(presentation.resets) { reset in
                        HStack(spacing: 10) {
                            Text(reset.inText)
                                .font(.system(size: 12, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Palette.foreground.color)
                                .frame(width: 44, alignment: .leading)
                            Circle()
                                .fill(reset.tint.color)
                                .frame(width: 6, height: 6)
                            Text(reset.label)
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.secondary.color)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(reset.atText)
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(Palette.faint.color)
                        }
                        .padding(.vertical, 7)
                        .overlay(alignment: .top) {
                            hairline(Palette.rowSeparator)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(
                            "\(reset.label), resets in \(reset.inText), "
                            + "at \(reset.atText)")
                    }
                }
            }
        }
    }

    private var spendCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Spend at a glance")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.foreground.color)
                    Spacer(minLength: 8)
                    Button("Review →", action: onOpenReport)
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.accent.color)
                        .accessibilityLabel("Review subscriptions")
                }

                if let spend = presentation.spend, let total = spend.totalMonthlyText {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(total)
                            .font(.system(size: 26, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(Palette.foreground.color)
                        if let plans = spend.planCountText {
                            Text(plans)
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.tertiary.color)
                        }
                    }
                    if !spend.segments.isEmpty {
                        spendBar(spend.segments)
                        spendLegend(spend.segments)
                    }
                    if let recoverable = spend.recoverableText {
                        Text(recoverable + "/mo recoverable"
                             + (spend.recoverableNote.map { " — \($0)" } ?? ""))
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.watch.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    // Never "$0": no configured price means nothing to say.
                    Text(presentation.spend?.fallbackText
                         ?? "Add your plan prices in Settings.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.tertiary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func spendBar(
        _ segments: [OverviewPresentation.SpendSegment]
    ) -> some View {
        GeometryReader { geometry in
            HStack(spacing: 2) {
                ForEach(segments) { segment in
                    Rectangle()
                        .fill(ProviderStyle.brand(segment.provider).color)
                        .frame(width: max(0, geometry.size.width
                                          * CGFloat(segment.fraction)
                                          - 2))
                }
            }
        }
        .frame(height: 10)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityHidden(true)
    }

    private func spendLegend(
        _ segments: [OverviewPresentation.SpendSegment]
    ) -> some View {
        HStack(spacing: 14) {
            ForEach(segments) { segment in
                HStack(spacing: 5) {
                    Circle()
                        .fill(ProviderStyle.brand(segment.provider).color)
                        .frame(width: 6, height: 6)
                    Text(segment.label)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(Palette.tertiary.color)
                        .fixedSize()
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// Twenty-four hours of usage as one unlabelled line: shape only, because the
/// exact figures already have their own column.
struct Sparkline: View {
    let series: HistorySeries
    let tint: RGB

    var body: some View {
        GeometryReader { geometry in
            let points = series.segments.flatMap(\.points)
            Path { path in
                guard points.count > 1 else { return }
                for (index, point) in points.enumerated() {
                    let x = geometry.size.width
                        * CGFloat(index) / CGFloat(points.count - 1)
                    let y = geometry.size.height
                        * CGFloat(1 - min(max(point.percent, 0), 100) / 100)
                    if index == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
            }
            .stroke(tint.color, style: StrokeStyle(lineWidth: 1.5,
                                                   lineCap: .round,
                                                   lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

/// The dashboard's standard surface: a hairline-bordered translucent card.
struct DashboardCard<Content: View>: View {
    var cornerRadius: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 16)
            .padding(.horizontal, 18)
            .background(Color.white.opacity(Palette.cardFill),
                        in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(Color.white.opacity(Palette.cardStroke),
                                  lineWidth: 1)
            }
    }
}

/// A table row that lights on hover, so a clickable row is distinguishable
/// from a static one before the click.
struct HoverRowButtonStyle: ButtonStyle {
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.white.opacity(
                isHovering || configuration.isPressed ? 0.03 : 0))
            .onHover { isHovering = $0 }
    }
}
