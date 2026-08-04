import SwiftUI

/// Today's plan, compact, at the top of Overview.
struct TodayPlanCard: View {
    let presentation: TodayPlanPresentation
    var onPlanTask: () -> Void = {}
    var onAdjustGoal: (Double) -> Void = { _ in }
    var currentGoalHours: Double = DailyGoalLimits.fallbackHours

    @State private var isAdjusting = false
    @State private var draftGoal: Double = DailyGoalLimits.fallbackHours

    var body: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 10) {
                header
                progressBar
                details
                actions
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(presentation.title)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
            Spacer(minLength: 8)
            Text(presentation.progressText)
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Palette.secondary.color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.accessibilityLabel)
        .accessibilityAddTraits(.isHeader)
    }

    private var progressBar: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(Palette.track))
                Capsule()
                    .fill(Palette.accent.color)
                    .frame(width: geometry.size.width
                           * CGFloat(min(max(presentation.progressFraction, 0), 1)))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let recommendation = presentation.recommendationText {
                Text(recommendation)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.foreground.color)
            }
            if let reset = presentation.nextResetText {
                Text(reset)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(Palette.tertiary.color)
            }
            if let uncovered = presentation.uncoveredText {
                Text(uncovered)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.watch.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let estimated = presentation.estimatedText {
                Text(estimated)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.faint.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let source = presentation.goalSourceText {
                Text(source)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.faint.color)
            }
        }
        .accessibilityHidden(true)
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Button("Plan a task", action: onPlanTask)
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.accent.color)

            Button("Adjust today's goal") {
                draftGoal = currentGoalHours
                isAdjusting = true
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(Palette.tertiary.color)
            .popover(isPresented: $isAdjusting) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Today's goal")
                        .font(.system(size: 12, weight: .semibold))
                    Stepper(value: $draftGoal, in: DailyGoalLimits.range,
                            step: 0.5) {
                        Text(UsageCoordinator.shortDuration(draftGoal * 3_600))
                            .font(.system(size: 12))
                            .monospacedDigit()
                    }
                    .accessibilityLabel("Today's goal")
                    .accessibilityValue(
                        UsageCoordinator.proseDuration(draftGoal * 3_600))
                    Button("Save") {
                        onAdjustGoal(draftGoal)
                        isAdjusting = false
                    }
                }
                .padding(14)
                .frame(width: 220)
            }

            Spacer(minLength: 0)
        }
    }
}
