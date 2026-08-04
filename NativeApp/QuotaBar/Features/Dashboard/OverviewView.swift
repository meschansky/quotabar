import SwiftUI

/// The dashboard's home page: where to work now, every provider at a glance,
/// what resets next, and what the whole stack costs.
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

    private let columns = [GridItem(.flexible(), spacing: 14),
                           GridItem(.flexible(), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                banner
                if let todayPlan {
                    TodayPlanCard(presentation: todayPlan,
                                  onPlanTask: onPlanTask,
                                  onAdjustGoal: onAdjustGoal,
                                  currentGoalHours: currentGoalHours)
                }
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(presentation.cards) { providerCard($0) }
                }
                bottomRow
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity)
        .background(Palette.background.color)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Overview")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
            Spacer(minLength: 12)
            Text(presentation.dateText)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Palette.faint.color)
        }
    }

    // MARK: - Recommendation

    @ViewBuilder
    private var banner: some View {
        if let banner = presentation.banner {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("RECOMMENDED NOW")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.66)
                        .foregroundStyle(Palette.accent.color)
                    HStack(alignment: .center, spacing: 10) {
                        ProviderMark(provider: banner.provider, size: 26,
                                     isSelected: true, cornerRadius: 7)
                        Text(banner.headline)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Palette.foreground.color)
                        Text(banner.capacityChip)
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Palette.accent.color)
                            .padding(.vertical, 2)
                            .padding(.horizontal, 8)
                            .background(Palette.accent.color.opacity(0.14),
                                        in: RoundedRectangle(cornerRadius: 5))
                    }
                    if let detail = banner.detailText {
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.tertiary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                VStack(spacing: 5) {
                    ForEach(banner.readinessChips) { readinessChip($0) }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.accent.color.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Palette.accent.color.opacity(0.20), lineWidth: 1)
            }
        } else if let learning = presentation.learningText {
            Text(learning)
                .font(.system(size: 12))
                .foregroundStyle(Palette.tertiary.color)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.accent.color.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Palette.accent.color.opacity(0.20),
                                      lineWidth: 1)
                }
        }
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
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
            .padding(.horizontal, 9)
            .background(fill, in: RoundedRectangle(cornerRadius: 5))
    }

    // MARK: - Provider cards

    private func providerCard(_ card: OverviewPresentation.Card) -> some View {
        Button { onSelectProvider(card.provider) } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 9) {
                    ProviderMark(provider: card.provider, size: 22,
                                 isSelected: true, cornerRadius: 6)
                    Text(card.provider.displayName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Palette.foreground.color)
                    Spacer(minLength: 8)
                    Text(card.percentText)
                        .font(.system(size: 18, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle((card.barTint ?? Palette.tertiary).color)
                }

                if let used = card.usedPercent {
                    CapacityBar(percent: used,
                                projectedPercent: card.projectedPercent,
                                threshold: card.threshold)
                }

                HStack(alignment: .top, spacing: 8) {
                    Text(card.noteText ?? card.recoveryText ?? "")
                        .font(.system(size: 11))
                        .foregroundStyle((card.noteTint ?? Palette.faint).color)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    if let reset = card.resetText {
                        Text(reset)
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(Palette.faint.color)
                            .fixedSize()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(HoverCardButtonStyle())
        .accessibilityLabel(cardAccessibilityLabel(card))
    }

    private func cardAccessibilityLabel(
        _ card: OverviewPresentation.Card
    ) -> String {
        var parts = [card.provider.displayName]
        parts.append(card.usedPercent == nil
                     ? "no data" : "\(card.percentText) used")
        if let note = card.noteText ?? card.recoveryText { parts.append(note) }
        if let reset = card.resetText { parts.append(reset) }
        return parts.joined(separator: ", ")
    }

    // MARK: - Next resets and spend

    private var bottomRow: some View {
        HStack(alignment: .top, spacing: 14) {
            resetsCard.frame(maxWidth: .infinity)
            spendCard.frame(maxWidth: .infinity)
        }
    }

    private var resetsCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Next resets")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.foreground.color)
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
                                .frame(width: 40, alignment: .leading)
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
            VStack(alignment: .leading, spacing: 8) {
                Text("Spend at a glance")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.foreground.color)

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

                Button("Review subscriptions →", action: onOpenReport)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.accent.color)
                    .accessibilityLabel("Review subscriptions")
            }
        }
    }
}

/// The dashboard's standard surface: a hairline-bordered translucent card.
struct DashboardCard<Content: View>: View {
    var cornerRadius: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .background(Color.white.opacity(Palette.cardFill),
                        in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(Color.white.opacity(Palette.cardStroke),
                                  lineWidth: 1)
            }
    }
}

/// A card that lifts on hover, so a clickable card is distinguishable from a
/// static one before the click.
private struct HoverCardButtonStyle: ButtonStyle {
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        let raised = isHovering || configuration.isPressed
        return configuration.label
            .background(Color.white.opacity(raised ? Palette.cardHoverFill
                                                   : Palette.cardFill),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.white.opacity(raised
                                                      ? Palette.cardHoverStroke
                                                      : Palette.cardStroke),
                                  lineWidth: 1)
            }
            .onHover { isHovering = $0 }
    }
}
