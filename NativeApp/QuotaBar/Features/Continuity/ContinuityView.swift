import SwiftUI

/// Dashboard page for Continuity Mode: consent, session list, and preview.
struct ContinuityView: View {
    let presentation: ContinuityPresentation
    let draft: HandoffDraft?
    let preview: HandoffPack?
    let workspaceEvidence: WorkspaceEvidence?
    var selectedSessionID: String?
    var selectedTarget: ProviderID?
    var availableTargets: [ProviderID] = []
    var isPreparing = false

    var onEnable: () -> Void = {}
    var onRefresh: () -> Void = {}
    var onSelectSession: (String) -> Void = { _ in }
    var onSelectTarget: (ProviderID) -> Void = { _ in }
    var onPrepare: () -> Void = {}
    var onUpdateDraft: (HandoffDraft) -> Void = { _ in }
    var onDismissPreview: () -> Void = {}
    var onCopyHandoff: () -> Void = {}
    var onCopyLaunchCommand: () -> Void = {}
    var onOpenTerminal: () -> Void = {}
    var onPrepareReturn: (String) -> Void = { _ in }
    var onConfirmRelaySession: (String, String) -> Void = { _, _ in }
    var onRejectRelaySession: (String, String) -> Void = { _, _ in }
    var onCompleteRelay: (String) -> Void = { _ in }
    var onStopTrackingRelay: (String) -> Void = { _ in }

    @State private var riskConfirmed = false
    @State private var successBanner: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if presentation.mode == .preview {
                    previewEditor
                } else {
                    stateCard
                    if !presentation.relayCards.isEmpty {
                        relayList
                    }
                    if !presentation.sessionLines.isEmpty {
                        sessionList
                    }
                }
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.background.color)
        .onChange(of: draft) { newDraft in
            if newDraft == nil { riskConfirmed = false }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Continuity")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
            Text(presentation.headline)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.foreground.color)
                .accessibilityIdentifier("continuity-headline")
            Text(presentation.body)
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
            if let disclosure = presentation.targetDisclosure {
                Text(disclosure)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.accent.color)
            }
            if let banner = successBanner {
                Text(banner)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.ok.color)
                    .accessibilityIdentifier("continuity-copy-success")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(presentation.accessibilitySummary)
    }

    // MARK: - State card

    private var stateCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 12) {
                if let suggestion = presentation.suggestionLine {
                    Text(suggestion)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.watch.color)
                }
                if isPreparing {
                    preparingRow
                } else {
                    HStack(spacing: 10) {
                        primaryButton
                        if presentation.secondaryButtonTitle != nil {
                            secondaryButton
                        }
                    }
                }
            }
        }
    }

    private var preparingRow: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .progressViewStyle(.circular)
            Text("Preparing handoff — reading the workspace…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.secondary.color)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Preparing handoff")
        .accessibilityIdentifier("continuity-preparing")
    }

    private var primaryButton: some View {
        Button {
            switch presentation.mode {
            case .off: onEnable()
            case .ready, .atRisk: onPrepare()
            case .scanning, .noRecentSession, .failed: onRefresh()
            case .preview: copyHandoffTapped()
            }
        } label: {
            Text(presentation.primaryButtonTitle)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Palette.accent.color.opacity(0.18),
                            in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(Palette.accent.color)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(presentation.primaryButtonTitle)
        .accessibilityIdentifier("continuity-primary")
    }

    private var secondaryButton: some View {
        Button {
            if presentation.mode == .preview {
                successBanner = nil
                onDismissPreview()
            } else {
                onRefresh()
            }
        } label: {
            Text(presentation.secondaryButtonTitle ?? "Refresh")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.secondary.color)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("continuity-secondary")
    }

    // MARK: - Tracked handoffs

    private var relayList: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Active handoff")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.tertiary.color)
                ForEach(presentation.relayCards) { card in
                    relayCard(card)
                    if card.id != presentation.relayCards.last?.id {
                        Divider().overlay(Color.white.opacity(0.08))
                    }
                }
            }
            .accessibilityIdentifier("continuity-relay-list")
        }
    }

    @ViewBuilder
    private func relayCard(_ card: ContinuityPresentation.RelayCard) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(card.headline)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.foreground.color)
                    .fixedSize(horizontal: false, vertical: true)
                Text(card.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(card.accessibilityLabel)

            ForEach(card.candidates) { candidate in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(candidate.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.foreground.color)
                        Text(candidate.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.tertiary.color)
                    }
                    Spacer()
                    Button("This one") {
                        onConfirmRelaySession(card.id, candidate.id)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Confirm \(candidate.title) picked up this handoff")
                    Button("Not this session") {
                        onRejectRelaySession(card.id, candidate.id)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("\(candidate.title) did not pick up this handoff")
                }
            }

            HStack(spacing: 10) {
                if card.canPrepareReturn {
                    Button("Prepare return handoff") { onPrepareReturn(card.id) }
                        .buttonStyle(.borderedProminent)
                        .disabled(isPreparing)
                        .accessibilityIdentifier("continuity-prepare-return")
                }
                Button("Mark complete") { onCompleteRelay(card.id) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("continuity-relay-complete")
                Button("Stop tracking") { onStopTrackingRelay(card.id) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("continuity-relay-stop")
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Sessions

    private var sessionList: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("Recent sessions")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.tertiary.color)
                ForEach(presentation.sessionLines) { line in
                    Button {
                        onSelectSession(line.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(line.title)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Palette.foreground.color)
                                Text(line.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Palette.tertiary.color)
                            }
                            Spacer()
                            if selectedSessionID == line.id {
                                Text(isPreparing ? "Preparing…" : "Selected")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Palette.accent.color)
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isPreparing)
                    .accessibilityLabel("\(line.title), \(line.subtitle)")
                }
            }
        }
    }

    // MARK: - Preview editor

    private var previewEditor: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let warning = presentation.riskWarning {
                riskBanner(warning)
            }
            targetPicker
            editorField("Objective",
                        placeholder: "What should the next assistant finish? The last prompt is filled in when QuotaBar can read one.",
                        text: draftBinding(\.objective), height: 90)
            editorField("Previous assistant state",
                        placeholder: "Where the previous assistant left off.",
                        text: draftBinding(\.previousState), height: 90)
            editorField("Your notes",
                        placeholder: "Anything the transcript does not say — constraints, dead ends, what not to touch.",
                        text: draftBinding(\.userNotes), height: 60)
            if let evidence = workspaceEvidence {
                evidenceCard(evidence)
            }
            if let markdown = preview?.markdown {
                markdownPreview(markdown)
            }
            actionRow
        }
    }

    private var targetPicker: some View {
        let targets = availableTargets.filter { $0 != preview?.source }
        return Group {
            if targets.count > 1 {
                HStack(spacing: 8) {
                    Text("Hand off to")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.tertiary.color)
                    ForEach(targets, id: \.self) { target in
                        let isSelected = target == preview?.target
                        Button {
                            onSelectTarget(target)
                        } label: {
                            Text(target.displayName)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    isSelected
                                        ? Palette.accent.color.opacity(0.18)
                                        : Color.white.opacity(0.05),
                                    in: Capsule())
                                .foregroundStyle(isSelected
                                    ? Palette.accent.color
                                    : Palette.secondary.color)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Hand off to \(target.displayName)")
                        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                    }
                }
                .accessibilityIdentifier("continuity-target-picker")
            }
        }
    }

    private func draftBinding(
        _ keyPath: WritableKeyPath<HandoffDraft, String>
    ) -> Binding<String> {
        Binding(
            get: { draft?[keyPath: keyPath] ?? "" },
            set: { newValue in
                guard var updated = draft else { return }
                updated[keyPath: keyPath] = newValue
                onUpdateDraft(updated)
            })
    }

    private func riskBanner(_ warning: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(warning)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.watch.color)
            Toggle(isOn: $riskConfirmed) {
                Text("I reviewed the handoff for secrets")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondary.color)
            }
            .toggleStyle(.checkbox)
            .accessibilityLabel("Confirm risk review before copying")
            .accessibilityIdentifier("continuity-risk-confirm")
        }
        .padding(12)
        .background(Palette.watch.color.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 10))
    }

    private func editorField(
        _ title: String,
        placeholder: String,
        text: Binding<String>,
        height: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Palette.tertiary.color)
            ZStack(alignment: .topLeading) {
                TextEditor(text: text)
                    .font(.system(size: 13))
                    .frame(minHeight: height)
                    .padding(8)
                    .background(Color.white.opacity(0.04),
                                in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel(title)
                if text.wrappedValue.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.faint.color)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 16)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func evidenceCard(_ evidence: WorkspaceEvidence) -> some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 6) {
                Text("Workspace evidence")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.tertiary.color)
                if let branch = evidence.branch {
                    Text("Branch: \(branch)")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondary.color)
                        .textSelection(.enabled)
                }
                if let subject = evidence.lastCommitSubject {
                    Text("Last commit: \(subject)")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondary.color)
                        .textSelection(.enabled)
                }
                if let reason = evidence.unavailableReason {
                    Text("\(ContinuityPresentation.gitUnavailablePrefix): \(reason)")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.watch.color)
                }
                if let path = preview?.projectURL.path {
                    Text("Project: \(path)")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.faint.color)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("continuity-project-path")
                }
            }
        }
    }

    private func markdownPreview(_ markdown: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Handoff preview")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Palette.tertiary.color)
            Text(markdown)
                .font(.system(size: 12).monospaced())
                .foregroundStyle(Palette.secondary.color)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.white.opacity(0.03),
                            in: RoundedRectangle(cornerRadius: 8))
                .accessibilityIdentifier("continuity-markdown-preview")
        }
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button("Copy handoff") { copyHandoffTapped() }
                .buttonStyle(.borderedProminent)
                .disabled(!canCopy)
                .accessibilityIdentifier("continuity-copy-handoff")
            Button("Copy launch command") {
                onCopyLaunchCommand()
                flash(ContinuityPresentation.commandCopySuccess)
            }
            .buttonStyle(.bordered)
            .disabled(preview == nil)
            .accessibilityIdentifier("continuity-copy-command")
            Button("Open Terminal") { onOpenTerminal() }
                .buttonStyle(.bordered)
                .disabled(preview == nil)
                .accessibilityIdentifier("continuity-open-terminal")
            Spacer()
            Button("Close preview") {
                successBanner = nil
                onDismissPreview()
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("continuity-close-preview")
        }
    }

    private var canCopy: Bool {
        guard preview != nil else { return false }
        if presentation.riskWarning != nil { return riskConfirmed }
        return true
    }

    private func copyHandoffTapped() {
        guard canCopy else { return }
        onCopyHandoff()
        flash(ContinuityPresentation.copySuccess)
    }

    private func flash(_ message: String) {
        successBanner = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if successBanner == message { successBanner = nil }
        }
    }
}
