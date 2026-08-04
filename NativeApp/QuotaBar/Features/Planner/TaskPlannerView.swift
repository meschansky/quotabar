import SwiftUI

/// "Can I finish this?" — and, by changing any input, "what if I…".
///
/// Recomputation is local and synchronous: the engine is pure, so there is
/// nothing to await and nothing to write. Scenario inputs live in view state
/// only; the planner takes a duration, not a description, so there is no task
/// text to store, log or export.
struct TaskPlannerView: View {
    let snapshots: [UsageSnapshot]
    let advisor: AdvisorSummary
    let threshold: Double
    let now: Date

    @State private var duration: TimeInterval = 2 * 3_600
    @State private var parallelSessions = 1
    @State private var usesDeadline = false
    @State private var deadline = Date()
    @State private var preferred: ProviderID?
    @State private var startMode = StartMode.now
    @State private var customStart = Date()
    /// Seeded once so a learned session length does not overwrite an input the
    /// user has already changed.
    @State private var hasSeeded = false

    private enum StartMode: String, CaseIterable, Identifiable {
        case now, afterReset, custom
        var id: String { rawValue }
        var label: String {
            switch self {
            case .now: "Now"
            case .afterReset: "After next reset"
            case .custom: "Custom"
            }
        }
    }

    /// The scenario recomputes as inputs change: the engine is pure and
    /// synchronous, so there is nothing to await and no reason to make the
    /// user press a button to see the consequence of a slider they just moved.
    private var plan: TaskPlan {
        TaskPlannerEngine().plan(
            TaskPlanRequest(
                duration: duration,
                deadline: usesDeadline ? deadline : nil,
                preferredProvider: preferred,
                parallelSessions: parallelSessions,
                start: startMode == .now ? .now
                    : (startMode == .afterReset ? .afterNextReset
                                                : .at(customStart))),
            snapshots: snapshots, advisor: advisor, now: now)
    }

    private var presentation: TaskPlannerPresentation {
        TaskPlannerPresentation(plan: plan, advisor: advisor,
                                threshold: threshold, now: now)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                HStack(alignment: .top, spacing: 14) {
                    inputCard.frame(width: 320)
                    VStack(alignment: .leading, spacing: 14) {
                        if !presentation.errorMessages.isEmpty { errorCard }
                        if let card = presentation.recommended {
                            recommendationCard(card)
                        } else {
                            noFitCard
                        }
                        if !presentation.rows.isEmpty { comparison }
                        disclosureFooter
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: 1120)
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
        .background(Palette.background.color)
        .onAppear(perform: seedDefaults)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("Planner")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
                .accessibilityAddTraits(.isHeader)
            Text("Scenarios are simulated locally against live readings — "
                 + "nothing is stored.")
                .font(.system(size: 11))
                .foregroundStyle(Palette.faint.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Button("Reset scenario", action: reset)
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.accent.color)
                .fixedSize()
        }
    }

    // MARK: - Input

    private var inputCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 14) {
                Text("SCENARIO")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(Palette.faint.color)

                HStack(spacing: 6) {
                    ForEach(presentation.presets) { preset in
                        presetButton(preset)
                    }
                }
                if let disclosure = presentation.presetDisclosure {
                    Text(disclosure)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.faint.color)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 6) {
                    row("Task length", UsageCoordinator.shortDuration(duration))
                    Slider(value: $duration,
                           in: 900...TaskPlanLimits.maximumDuration,
                           step: 900)
                        .tint(Palette.accent.color)
                        .accessibilityLabel("Task length")
                        .accessibilityValue(
                            UsageCoordinator.proseDuration(duration))
                }

                Stepper(value: $parallelSessions,
                        in: TaskPlanLimits.parallelSessions) {
                    row("Sessions running at once", "\(parallelSessions)")
                }
                .accessibilityLabel("Sessions running at once")
                .accessibilityValue("\(parallelSessions)")

                Toggle(isOn: $usesDeadline) { row("Has a deadline", "") }
                    .toggleStyle(QuotaToggleStyle())
                if usesDeadline {
                    DatePicker("Deadline", selection: $deadline,
                               in: now...now.addingTimeInterval(7 * 86_400))
                        .datePickerStyle(.compact)
                        .font(.system(size: 12))
                }

                HStack {
                    Text("Start")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.foreground.color)
                    Spacer(minLength: 12)
                    SettingsSegmented(
                        options: StartMode.allCases.map { ($0, $0.label) },
                        selection: $startMode,
                        accessibilityLabel: "Start")
                }
                if startMode == .custom {
                    DatePicker("Start at", selection: $customStart,
                               in: now...now.addingTimeInterval(
                                TaskPlanLimits.maximumStartOffset))
                        .datePickerStyle(.compact)
                        .font(.system(size: 12))
                }

                HStack {
                    Text("Prefer")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.foreground.color)
                    Spacer(minLength: 12)
                    Picker("Preferred provider", selection: $preferred) {
                        Text("No preference").tag(ProviderID?.none)
                        ForEach(snapshots.map(\.provider), id: \.self) { provider in
                            Text(provider.displayName).tag(ProviderID?.some(provider))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }

                Text("Results update as you change inputs. Pace is measured "
                     + "from your own session logs.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.faint.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(Color.white.opacity(Palette.hairline))
                            .frame(height: 1)
                    }
            }
        }
    }

    private func presetButton(_ preset: TaskPlannerPresentation.Preset) -> some View {
        let isSelected = abs(duration - preset.duration) < 1
        return Button { duration = preset.duration } label: {
            VStack(spacing: 1) {
                Text(preset.label)
                    .font(.system(size: 11,
                                  weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Text(preset.detail)
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(Palette.faint.color)
            }
            .foregroundStyle(isSelected ? Palette.accent.color
                                        : Palette.tertiary.color)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .padding(.horizontal, 4)
            .background(isSelected ? Palette.accent.color.opacity(0.12)
                                   : Color.white.opacity(0.03),
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(isSelected
                                  ? Palette.accent.color.opacity(0.35)
                                  : Color.white.opacity(Palette.cardStroke),
                                  lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(preset.label), \(preset.detail)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Palette.foreground.color)
            Spacer(minLength: 12)
            if !value.isEmpty {
                Text(value)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Palette.secondary.color)
            }
        }
    }

    // MARK: - Output

    private var errorCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(presentation.errorMessages, id: \.self) { message in
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.over.color)
                }
            }
        }
    }

    private func recommendationCard(
        _ card: TaskPlannerPresentation.Row
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ProviderMark(provider: card.provider, size: 26,
                             isSelected: true, cornerRadius: 7)
                Text(card.name)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Palette.foreground.color)
                verdictChip(card)
                Spacer(minLength: 8)
                if let finish = card.finishText {
                    Text(finish)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(Palette.tertiary.color)
                }
            }
            ScenarioBar(currentPercent: card.currentPercent,
                        projectedPercent: card.projectedPercent,
                        threshold: card.threshold,
                        crossesResetAtFraction: card.resetFraction)
            Text(card.explanation)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.foreground.color)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if let limiting = card.limitingText {
                    Text(limiting)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.faint.color)
                }
                if let fallback = presentation.fallbackText {
                    Text("· \(fallback)")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.faint.color)
                }
                Spacer(minLength: 0)
                if let wait = presentation.waitText {
                    Text(wait)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.accent.color)
                }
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.accessibilityLabel)
    }

    /// Shown instead of a recommendation, so the answer is stated rather than
    /// left as an empty space the user has to interpret. The wording comes
    /// from the presentation, which distinguishes "nothing fits" from "still
    /// learning" — only the former is an alarming result.
    private var noFitCard: some View {
        let isRefusal = !presentation.rows.isEmpty
        let tint = isRefusal ? Palette.over : Palette.tertiary
        return VStack(alignment: .leading, spacing: 6) {
            Text(presentation.headline)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
                .fixedSize(horizontal: false, vertical: true)
            if let subhead = presentation.subhead {
                Text(subhead)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.tertiary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.color.opacity(isRefusal ? 0.08 : 0.05),
                    in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(tint.color.opacity(isRefusal ? 0.22 : 0.14),
                              lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }

    private var comparison: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("Every provider")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.foreground.color)
                    Spacer(minLength: 8)
                    Text("DASHED = SCENARIO")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.7)
                        .foregroundStyle(Palette.faint.color)
                }
                ForEach(presentation.rows) { row in
                    comparisonRow(row)
                }
            }
        }
    }

    private func comparisonRow(
        _ row: TaskPlannerPresentation.Row
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                ProviderMark(provider: row.provider, size: 20,
                             isSelected: true, cornerRadius: 6)
                Text(row.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.foreground.color)
                verdictChip(row)
                Spacer(minLength: 8)
                Text(row.remainingText)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Palette.secondary.color)
            }
            ScenarioBar(currentPercent: row.currentPercent,
                        projectedPercent: row.projectedPercent,
                        threshold: row.threshold,
                        crossesResetAtFraction: row.resetFraction,
                        height: 12, verticalInset: 3)
            HStack(spacing: 8) {
                Text(row.explanation)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.faint.color)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                ForEach(row.disclosures, id: \.self) { disclosure in
                    Text(disclosure)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.watch.color)
                        .padding(.vertical, 2)
                        .padding(.horizontal, 6)
                        .background(Palette.watch.color.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 4))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
    }

    private func verdictChip(_ row: TaskPlannerPresentation.Row) -> some View {
        Text(row.verdictChip)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(row.verdictTint.color)
            .padding(.vertical, 3)
            .padding(.horizontal, 8)
            .background(row.verdictTint.color.opacity(0.13),
                        in: RoundedRectangle(cornerRadius: 5))
    }

    private var disclosureFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let note = presentation.evidenceNote {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.faint.color)
            }
            ForEach(presentation.assumptions, id: \.self) { assumption in
                Text(assumption)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.faint.color)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Actions

    private func seedDefaults() {
        guard !hasSeeded else { return }
        hasSeeded = true
        if let feature = advisor.taskSizes?[.feature] {
            duration = feature * 3_600
        }
        deadline = now.addingTimeInterval(4 * 3_600)
        customStart = now.addingTimeInterval(3_600)
    }

    private func reset() {
        parallelSessions = 1
        usesDeadline = false
        preferred = nil
        startMode = .now
        hasSeeded = false
        seedDefaults()
    }
}
