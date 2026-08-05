import SwiftUI

/// The Spike Guard card, used in provider detail (expanded) and the menu-bar
/// popover (compact).
///
/// Every string and every number arrives already decided in
/// `SpikeGuardPresentation`; this file lays out text and buttons. The project
/// list is transient evidence being drawn, never stored — and it is behind an
/// expansion, because "which of my projects is doing this" is a question the
/// user asks, not an answer the card volunteers.
struct SpikeGuardView: View {
    enum Style: Equatable, Sendable {
        /// Provider detail: the full card.
        case expanded
        /// Menu-bar popover: headline, one line, and the actions.
        case compact
    }

    let presentation: SpikeGuardPresentation
    let style: Style
    @Binding var isExpanded: Bool
    let onExpected: () -> Void
    let onRemind: () -> Void
    let onSilence: () -> Void
    let onViewProvider: () -> Void
    let onCopyGuidance: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `isExpanded` defaults to a constant binding so a caller that never wants
    /// the project list — the menu bar — does not have to own state for it.
    init(presentation: SpikeGuardPresentation,
         style: Style = .expanded,
         isExpanded: Binding<Bool> = .constant(false),
         onExpected: @escaping () -> Void = {},
         onRemind: @escaping () -> Void = {},
         onSilence: @escaping () -> Void = {},
         onViewProvider: @escaping () -> Void = {},
         onCopyGuidance: @escaping () -> Void = {}) {
        self.presentation = presentation
        self.style = style
        self._isExpanded = isExpanded
        self.onExpected = onExpected
        self.onRemind = onRemind
        self.onSilence = onSilence
        self.onViewProvider = onViewProvider
        self.onCopyGuidance = onCopyGuidance
    }

    var body: some View {
        switch presentation.state {
        case .hidden:
            EmptyView()
        case .warmingUp, .watching, .unavailable:
            quietRow
        case .active, .cooldown:
            card
        }
    }

    // MARK: - Quiet states

    /// Nothing has gone wrong, so nothing alarms: one line, no actions, no
    /// tint. A warming or unjudged window that shouted would train the user to
    /// ignore the card that matters.
    private var quietRow: some View {
        container {
            VStack(alignment: .leading, spacing: 4) {
                Text(presentation.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.secondary.color)
                Text(presentation.summary)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.tertiary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.accessibilityLabel)
        .accessibilityIdentifier("spike-guard-quiet")
    }

    // MARK: - Live event

    private var card: some View {
        container {
            VStack(alignment: .leading, spacing: 12) {
                header
                numbers
                if let advice = presentation.recommendation {
                    Text(advice)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.secondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let notice = presentation.alertsDisabledNotice {
                    Text(notice)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.tertiary.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("spike-guard-alerts-off")
                }
                actions
                if !presentation.projects.isEmpty { projectSection }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(presentation.accessibilityLabel)
        .accessibilityIdentifier("spike-guard-card")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let eyebrow = presentation.eyebrow {
                Text(eyebrow)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.faint.color)
                    .textCase(.uppercase)
            }
            // Identified so a UI test can read the exact copy: SwiftUI hands a
            // container's identifier to its children, so without one of their
            // own these two are only reachable as "spike-guard-card".
            Text(presentation.title)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("spike-guard-title")
            Text(presentation.summary)
                .font(.system(size: 11))
                .foregroundStyle(Palette.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("spike-guard-summary")
        }
    }

    /// Colour is never the only carrier: each value is its own labelled text.
    private var numbers: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            ForEach([presentation.impactText, presentation.rateText,
                     presentation.projectionText].compactMap { $0 }, id: \.self) {
                text in
                Text(text)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Palette.foreground.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            action(SpikeGuardPresentation.expectedActionTitle,
                   identifier: "spike-guard-expected", action: onExpected)
            action(SpikeGuardPresentation.remindActionTitle,
                   identifier: "spike-guard-remind", action: onRemind)
            action(SpikeGuardPresentation.silenceActionTitle,
                   identifier: "spike-guard-silence", action: onSilence)
            if style == .compact {
                action("View provider", identifier: "spike-guard-view-provider",
                       action: onViewProvider)
            }
            if presentation.copyGuidanceText != nil {
                action(SpikeGuardPresentation.copyActionTitle,
                       identifier: "spike-guard-copy", action: onCopyGuidance)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func action(_ title: String, identifier: String,
                        action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel(title)
            .accessibilityIdentifier(identifier)
    }

    // MARK: - Transient projects

    private var projectSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                    Text(isExpanded ? "Hide local sessions" : "Inspect local sessions")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Palette.accent.color)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded
                                ? "Hide local sessions"
                                : "Inspect local sessions")
            .accessibilityIdentifier("spike-guard-inspect")

            if isExpanded {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(presentation.projects) { project in
                        projectRow(project)
                    }
                    Text("Session counts are local evidence, not a measured share "
                         + "of your quota. Nothing here is stored.")
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.faint.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isExpanded)
    }

    private func projectRow(_ project: SpikeGuardPresentation.ProjectRow)
        -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(project.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.bulletText.color)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(project.sessionText)
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(Palette.faint.color)
            }
            Text(project.detail)
                .font(.system(size: 10))
                .foregroundStyle(Palette.tertiary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(project.name), \(project.sessionText), "
                            + project.detail)
        .accessibilityIdentifier("spike-guard-project")
    }

    // MARK: - Chrome

    /// Provider detail sits inside the dashboard's card treatment; the popover
    /// draws its own tinted block, the same way `ContinuityCard` does.
    @ViewBuilder
    private func container(@ViewBuilder content: () -> some View) -> some View {
        switch style {
        case .expanded:
            DashboardCard { content() }
        case .compact:
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .background(Palette.watch.color.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Palette.watch.color.opacity(0.28),
                                      lineWidth: 1)
                }
        }
    }
}
