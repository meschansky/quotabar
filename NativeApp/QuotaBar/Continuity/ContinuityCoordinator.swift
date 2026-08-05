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
    /// True while `prepare` is probing Git, which can take up to the command
    /// timeout. The page says so instead of looking stuck.
    @Published private(set) var isPreparing = false
    /// Tracked handoffs. Safe to publish: metadata only, no path or text.
    @Published private(set) var relays: [ContinuityRelayReceipt] = []

    private let sources: [any HandoffSessionSource]
    private let git: any GitWorkspaceProbing
    private let suggestionEngine: ContinuitySuggestionEngine
    private let packBuilder: HandoffPackBuilder
    private let riskScanner: HandoffRiskScanner
    private let relayEngine: ContinuityRelayEngine
    private weak var relayStore: (any ContinuityRelayStoring)?

    /// Full sessions keyed by opaque fingerprint. Never published.
    private var sessionCache: [String: HandoffSession] = [:]
    private var refreshGeneration: UInt64 = 0
    /// Set only while a return handoff is being previewed, so draft edits
    /// keep the "since handoff" section and copying can close the relay.
    private var returningRelayID: String?
    private var returnBaseline: ContinuityGitBaseline?
    private var returnBaselineDiffStat: String?

    init(
        sources: [any HandoffSessionSource] = [
            ClaudeHandoffSessionSource(),
            CodexHandoffSessionSource(),
        ],
        git: any GitWorkspaceProbing = GitWorkspaceProbe(),
        suggestionEngine: ContinuitySuggestionEngine = ContinuitySuggestionEngine(),
        packBuilder: HandoffPackBuilder = HandoffPackBuilder(),
        riskScanner: HandoffRiskScanner = HandoffRiskScanner(),
        relayEngine: ContinuityRelayEngine = ContinuityRelayEngine(),
        relayStore: (any ContinuityRelayStoring)? = nil
    ) {
        self.sources = sources
        self.git = git
        self.suggestionEngine = suggestionEngine
        self.packBuilder = packBuilder
        self.riskScanner = riskScanner
        self.relayEngine = relayEngine
        self.relayStore = relayStore
        self.relays = relayStore?.continuityRelayReceipts ?? []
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
                hasAssistantText: session.latestAssistantText != nil,
                projectFingerprint: ContinuityFingerprint.project(session.projectURL)))
        }
        sessionCache = cache

        reconcileRelays(
            sessions: summaries,
            advisor: advisor,
            enabledProviders: enabledProviders,
            connectionStates: connectionStates,
            now: now)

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
        clearReturnContext()
        isPreparing = true
        defer { isPreparing = false }

        let evidence = await git.evidence(for: session.projectURL)
        workspaceEvidence = evidence

        let draft = HandoffDraft(
            objective: session.latestUserText ?? "",
            previousState: session.latestAssistantText ?? "",
            userNotes: "")
        self.draft = draft

        preview = packBuilder.build(
            draft: draft,
            source: session.provider,
            target: target,
            projectURL: session.projectURL,
            evidence: evidence,
            suggestion: matchingSuggestion(sessionID: sessionID, target: target),
            risks: riskScanner.scan(session),
            generatedAt: now)
    }

    /// Rebuild the preview for a different target, keeping the user's edits.
    func selectTarget(_ target: ProviderID, now: Date = Date()) {
        guard let draft, selectedTarget != target else { return }
        selectedTarget = target
        updateDraft(draft, now: now)
    }

    /// Rebuild the preview from draft edits without rescanning transcripts.
    ///
    /// A text field losing focus can deliver its edit after the preview was
    /// dismissed; accepting it would resurrect a draft with no pack behind it
    /// and strand the page in preview mode.
    func updateDraft(_ draft: HandoffDraft, now: Date = Date()) {
        guard let sessionID = selectedSessionID,
              let session = sessionCache[sessionID],
              let target = selectedTarget,
              let evidence = workspaceEvidence
        else { return }
        self.draft = draft

        preview = packBuilder.build(
            draft: draft,
            source: session.provider,
            target: target,
            projectURL: session.projectURL,
            evidence: evidence,
            suggestion: matchingSuggestion(sessionID: sessionID, target: target),
            risks: riskScanner.scan(
                [draft.objective, draft.previousState, draft.userNotes]
                    .joined(separator: "\n")),
            generatedAt: now,
            baseline: returnBaseline,
            baselineDiffStat: returnBaselineDiffStat)
    }

    /// The live suggestion only describes this session and target pairing.
    /// Anything else would put a stale capacity claim in the handoff.
    private func matchingSuggestion(
        sessionID: String, target: ProviderID
    ) -> ContinuitySuggestion? {
        guard case .ready(_, let existing) = state,
              let existing,
              existing.sessionID == sessionID,
              existing.target == target
        else { return nil }
        return existing
    }

    /// Clear draft, built pack, and workspace evidence — keep session cache.
    func dismissPreview() {
        draft = nil
        preview = nil
        workspaceEvidence = nil
        selectedSessionID = nil
        selectedTarget = nil
        clearReturnContext()
    }

    /// Opt-out path: drop every sensitive field including the session cache.
    func clearSensitiveState() {
        dismissPreview()
        sessionCache = [:]
        state = .disabled
        refreshGeneration &+= 1
        relays = []
    }

    // MARK: - Relay

    /// Start tracking a handoff. Only ever called once the pack actually
    /// reached the clipboard — opening a preview tracks nothing.
    func beginRelay(afterCopying pack: HandoffPack, now: Date = Date()) {
        // A copied return handoff closes the relay it came from rather than
        // leaving it open forever; the new receipt tracks the other direction.
        var receipts = relays
        if let returningRelayID {
            receipts = relayEngine.complete(relayID: returningRelayID, in: receipts)
        }

        guard let sessionID = selectedSessionID,
              let session = sessionCache[sessionID],
              session.provider == pack.source
        else {
            persist(receipts, now: now)
            return
        }

        let receipt = ContinuityRelayReceipt(
            id: ContinuityFingerprint.make(
                [sessionID, pack.target.rawValue, "\(now.timeIntervalSince1970)"]),
            sourceProvider: pack.source,
            targetProvider: pack.target,
            sourceSessionID: sessionID,
            targetSessionID: nil,
            projectFingerprint: ContinuityFingerprint.project(session.projectURL),
            createdAt: now,
            pickedUpAt: nil,
            lastActivityAt: nil,
            gitBaseline: workspaceEvidence.map(ContinuityGitBaseline.init(evidence:)),
            status: .awaitingPickup)

        persist(receipts + [receipt], now: now)
    }

    /// Build the reverse handoff for a relay whose target session picked up.
    ///
    /// Reads the target session's current excerpts and the repository's
    /// current Git state; nothing about whether the work succeeded.
    func prepareReturnHandoff(relayID: String, now: Date = Date()) async {
        guard let receipt = relays.first(where: { $0.id == relayID }),
              let targetSessionID = receipt.targetSessionID,
              let session = sessionCache[targetSessionID]
        else { return }

        selectedSessionID = targetSessionID
        selectedTarget = receipt.sourceProvider
        returningRelayID = relayID
        returnBaseline = receipt.gitBaseline
        isPreparing = true
        defer { isPreparing = false }

        let evidence = await git.evidence(for: session.projectURL)
        workspaceEvidence = evidence
        if let baselineSHA = receipt.gitBaseline?.headSHA,
           baselineSHA != evidence.headSHA {
            returnBaselineDiffStat = await git.diffStat(
                for: session.projectURL, since: baselineSHA)
        } else {
            returnBaselineDiffStat = nil
        }

        let draft = HandoffDraft(
            objective: session.latestUserText ?? "",
            previousState: session.latestAssistantText ?? "",
            userNotes: "")
        self.draft = draft

        preview = packBuilder.build(
            draft: draft,
            source: receipt.targetProvider,
            target: receipt.sourceProvider,
            projectURL: session.projectURL,
            evidence: evidence,
            suggestion: nil,
            risks: riskScanner.scan(session),
            generatedAt: now,
            baseline: receipt.gitBaseline,
            baselineDiffStat: returnBaselineDiffStat)
    }

    func confirmRelaySession(relayID: String, sessionID: String,
                             now: Date = Date()) {
        persist(
            relayEngine.confirm(
                relayID: relayID, sessionID: sessionID, in: relays,
                sessions: publishedSessions, now: now),
            now: now)
    }

    func rejectRelaySession(relayID: String, sessionID: String,
                            now: Date = Date()) {
        persist(relayEngine.reject(relayID: relayID, sessionID: sessionID,
                                   in: relays),
                now: now)
    }

    func completeRelay(relayID: String, now: Date = Date()) {
        persist(relayEngine.complete(relayID: relayID, in: relays), now: now)
    }

    func stopTrackingRelay(relayID: String, now: Date = Date()) {
        if returningRelayID == relayID { clearReturnContext() }
        persist(relayEngine.stopTracking(relayID: relayID, in: relays), now: now)
    }

    private func reconcileRelays(
        sessions: [HandoffSessionSummary],
        advisor: AdvisorSummary,
        enabledProviders: Set<ProviderID>,
        connectionStates: [ProviderID: ConnectionState],
        now: Date
    ) {
        // The store is authoritative across relaunches; in tests without one,
        // the published list is.
        let stored = relayStore?.continuityRelayReceipts ?? relays
        guard !stored.isEmpty else {
            if !relays.isEmpty { relays = [] }
            return
        }
        let capacity = suggestionEngine.providersWithSpareCapacity(
            advisor: advisor,
            enabledProviders: enabledProviders,
            connectionStates: connectionStates)
        persist(
            relayEngine.reconcile(
                receipts: stored, sessions: sessions,
                providersWithCapacity: capacity, now: now),
            now: now)
    }

    private var publishedSessions: [HandoffSessionSummary] {
        if case .ready(let sessions, _) = state { return sessions }
        return []
    }

    private func persist(_ receipts: [ContinuityRelayReceipt], now: Date) {
        let pruned = ContinuityRelayEngine.prune(receipts, now: now)
        relays = pruned
        relayStore?.continuityRelayReceipts = pruned
    }

    private func clearReturnContext() {
        returningRelayID = nil
        returnBaseline = nil
        returnBaselineDiffStat = nil
    }
}
