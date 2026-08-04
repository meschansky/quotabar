import Foundation

/// Owns Continuity Mode's opt-in scans and every sensitive in-memory field.
///
/// Published UI state carries only redacted `HandoffSessionSummary` values.
/// Full sessions, drafts, built packs, and workspace evidence stay private
/// and clear on preview dismiss or feature opt-out.
@MainActor
final class ContinuityCoordinator: ObservableObject {

    @Published private(set) var state: ContinuityState = .disabled
    @Published private(set) var draft: HandoffDraft?
    @Published private(set) var preview: HandoffPack?
    @Published private(set) var workspaceEvidence: WorkspaceEvidence?
    @Published private(set) var selectedSessionID: String?
    @Published private(set) var selectedTarget: ProviderID?

    private let sources: [any HandoffSessionSource]
    private let git: any GitWorkspaceProbing
    private let suggestionEngine: ContinuitySuggestionEngine
    private let packBuilder: HandoffPackBuilder
    private let riskScanner: HandoffRiskScanner

    /// Full sessions keyed by opaque fingerprint. Never published.
    private var sessionCache: [String: HandoffSession] = [:]
    private var refreshGeneration: UInt64 = 0

    init(
        sources: [any HandoffSessionSource] = [
            ClaudeHandoffSessionSource(),
            CodexHandoffSessionSource(),
        ],
        git: any GitWorkspaceProbing = GitWorkspaceProbe(),
        suggestionEngine: ContinuitySuggestionEngine = ContinuitySuggestionEngine(),
        packBuilder: HandoffPackBuilder = HandoffPackBuilder(),
        riskScanner: HandoffRiskScanner = HandoffRiskScanner()
    ) {
        self.sources = sources
        self.git = git
        self.suggestionEngine = suggestionEngine
        self.packBuilder = packBuilder
        self.riskScanner = riskScanner
    }

    /// Scan recent sessions and publish safe summaries + a capacity suggestion.
    func refresh(
        enabled: Bool,
        home: URL,
        snapshots: [UsageSnapshot],
        forecasts: [ProviderID: [UsageForecast]],
        advisor: AdvisorSummary,
        enabledProviders: Set<ProviderID>,
        connectionStates: [ProviderID: ConnectionState],
        now: Date = Date()
    ) async {
        guard enabled else {
            state = .disabled
            return
        }

        refreshGeneration &+= 1
        let generation = refreshGeneration
        state = .scanning

        let since = now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon)
        let sources = self.sources

        // Child tasks per source so one failure cannot erase the other.
        var collected: [HandoffSession] = []
        await withTaskGroup(of: [HandoffSession].self) { group in
            for source in sources {
                group.addTask {
                    await source.recentSessions(home: home, since: since)
                }
            }
            for await batch in group {
                collected.append(contentsOf: batch)
            }
        }

        guard generation == refreshGeneration else { return }

        collected.sort { $0.modifiedAt > $1.modifiedAt }

        var cache: [String: HandoffSession] = [:]
        var summaries: [HandoffSessionSummary] = []
        for session in collected {
            cache[session.id] = session
            summaries.append(HandoffSessionSummary(
                id: session.id,
                provider: session.provider,
                projectName: session.projectURL.lastPathComponent,
                modifiedAt: session.modifiedAt,
                hasUserText: session.latestUserText != nil,
                hasAssistantText: session.latestAssistantText != nil))
        }
        sessionCache = cache

        let suggestion = suggestionEngine.suggest(
            sessions: summaries,
            forecasts: forecasts,
            advisor: advisor,
            enabledProviders: enabledProviders,
            connectionStates: connectionStates,
            now: now)

        if summaries.isEmpty {
            state = .noRecentSession
        } else {
            state = .ready(sessions: summaries, suggestion: suggestion)
        }
    }

    /// Load Git evidence and build a preview for the selected session.
    func prepare(
        sessionID: String,
        target: ProviderID,
        now: Date = Date()
    ) async {
        guard let session = sessionCache[sessionID] else { return }
        selectedSessionID = sessionID
        selectedTarget = target

        let evidence = await git.evidence(for: session.projectURL)
        workspaceEvidence = evidence

        let draft = HandoffDraft(
            objective: session.latestUserText ?? "",
            previousState: session.latestAssistantText ?? "",
            userNotes: "")
        self.draft = draft

        let risks = riskScanner.scan(session)
        let suggestion: ContinuitySuggestion?
        if case .ready(_, let existing) = state, existing?.sessionID == sessionID {
            suggestion = existing
        } else {
            suggestion = ContinuitySuggestion(
                sessionID: sessionID,
                source: session.provider,
                target: target,
                targetCapacityHours: 0,
                targetRateEstimated: false,
                reason: .cannotFitTypicalFeature)
        }

        preview = packBuilder.build(
            draft: draft,
            source: session.provider,
            target: target,
            projectURL: session.projectURL,
            evidence: evidence,
            suggestion: suggestion?.target == target ? suggestion : ContinuitySuggestion(
                sessionID: sessionID,
                source: session.provider,
                target: target,
                targetCapacityHours: suggestion?.targetCapacityHours ?? 0,
                targetRateEstimated: suggestion?.targetRateEstimated ?? false,
                reason: suggestion?.reason ?? .cannotFitTypicalFeature),
            risks: risks,
            generatedAt: now)
    }

    /// Rebuild the preview from draft edits without rescanning transcripts.
    func updateDraft(_ draft: HandoffDraft, now: Date = Date()) {
        self.draft = draft
        guard let sessionID = selectedSessionID,
              let session = sessionCache[sessionID],
              let target = selectedTarget,
              let evidence = workspaceEvidence
        else { return }

        let risks = riskScanner.scan(
            [draft.objective, draft.previousState, draft.userNotes]
                .joined(separator: "\n"))

        let suggestion: ContinuitySuggestion?
        if case .ready(_, let existing) = state {
            suggestion = existing
        } else {
            suggestion = nil
        }

        preview = packBuilder.build(
            draft: draft,
            source: session.provider,
            target: target,
            projectURL: session.projectURL,
            evidence: evidence,
            suggestion: suggestion,
            risks: risks,
            generatedAt: now)
    }

    /// Clear draft, built pack, and workspace evidence — keep session cache.
    func dismissPreview() {
        draft = nil
        preview = nil
        workspaceEvidence = nil
        selectedSessionID = nil
        selectedTarget = nil
    }

    /// Opt-out path: drop every sensitive field including the session cache.
    func clearSensitiveState() {
        dismissPreview()
        sessionCache = [:]
        state = .disabled
        refreshGeneration &+= 1
    }
}
