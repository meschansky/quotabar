import XCTest
@testable import QuotaBar

/// Not class-`@MainActor`: XCTest's `setUp`/`tearDown` are nonisolated on the
/// Xcode 16.4 toolchain CI uses, so MainActor isolation lives on each test.
final class ContinuityCoordinatorTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_840_000)
    private var fixtureHome: URL!

    override func setUpWithError() throws {
        fixtureHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-coord-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureHome,
                                                withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: fixtureHome)
    }

    @MainActor
    func testDisabledRefreshNeverTouchesTranscriptSources() async {
        let source = RecordingHandoffSource(provider: .claude)
        let coordinator = ContinuityCoordinator(
            sources: [source], git: StubGitWorkspaceProbe(),
            suggestionEngine: ContinuitySuggestionEngine(),
            packBuilder: HandoffPackBuilder())

        await coordinator.refresh(
            enabled: false, home: fixtureHome, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [],
            connectionStates: [:], now: now)

        XCTAssertEqual(source.callCount, 0)
        XCTAssertEqual(coordinator.state, .disabled)
    }

    @MainActor
    func testEnablingScansOnlyInjectedClaudeAndCodexSources() async throws {
        let project = try makeProject()
        let claude = RecordingHandoffSource(
            provider: .claude,
            sessions: [makeSession(id: "c1", provider: .claude, project: project,
                                   modified: now.addingTimeInterval(-60))])
        let codex = RecordingHandoffSource(
            provider: .codex,
            sessions: [makeSession(id: "x1", provider: .codex, project: project,
                                   modified: now.addingTimeInterval(-90))])
        let coordinator = ContinuityCoordinator(
            sources: [claude, codex], git: StubGitWorkspaceProbe())

        await coordinator.refresh(
            enabled: true, home: fixtureHome, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected], now: now)

        XCTAssertEqual(claude.callCount, 1)
        XCTAssertEqual(codex.callCount, 1)
        if case .ready(let sessions, _) = coordinator.state {
            XCTAssertEqual(Set(sessions.map(\.id)), Set(["c1", "x1"]))
        } else {
            XCTFail("expected ready state, got \(coordinator.state)")
        }
    }

    @MainActor
    func testSessionsOlderThan24HoursDisappear() async throws {
        let project = try makeProject()
        let source = RecordingHandoffSource(
            provider: .claude,
            sessions: [
                makeSession(id: "old", provider: .claude, project: project,
                            modified: now.addingTimeInterval(
                                -(ContinuityLimits.manualSessionHorizon + 60))),
            ])
        source.respectSince = true
        let coordinator = ContinuityCoordinator(
            sources: [source], git: StubGitWorkspaceProbe())
        await coordinator.refresh(
            enabled: true, home: fixtureHome, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude],
            connectionStates: [.claude: .connected], now: now)
        XCTAssertEqual(coordinator.state, .noRecentSession)
    }

    @MainActor
    func testNewestSessionsAreOrderedFirst() async throws {
        let project = try makeProject()
        let source = RecordingHandoffSource(
            provider: .claude,
            sessions: [
                makeSession(id: "older", provider: .claude, project: project,
                            modified: now.addingTimeInterval(-300)),
                makeSession(id: "newer", provider: .claude, project: project,
                            modified: now.addingTimeInterval(-30)),
            ])
        let coordinator = ContinuityCoordinator(
            sources: [source], git: StubGitWorkspaceProbe())
        await coordinator.refresh(
            enabled: true, home: fixtureHome, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude],
            connectionStates: [.claude: .connected], now: now)
        if case .ready(let sessions, _) = coordinator.state {
            XCTAssertEqual(sessions.map(\.id), ["newer", "older"])
        } else {
            XCTFail("expected ready")
        }
    }

    @MainActor
    func testSourceFailureDoesNotEraseOtherSourceSessions() async throws {
        let project = try makeProject()
        let good = RecordingHandoffSource(
            provider: .claude,
            sessions: [makeSession(id: "ok", provider: .claude, project: project,
                                   modified: now.addingTimeInterval(-60))])
        let empty = RecordingHandoffSource(provider: .codex, sessions: [])
        let coordinator = ContinuityCoordinator(
            sources: [good, empty], git: StubGitWorkspaceProbe())
        await coordinator.refresh(
            enabled: true, home: fixtureHome, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected], now: now)
        if case .ready(let sessions, _) = coordinator.state {
            XCTAssertEqual(sessions.map(\.id), ["ok"])
        } else {
            XCTFail("expected ready with the surviving source")
        }
    }

    @MainActor
    func testPreparingLoadsGitOnlyForSelectedSession() async throws {
        let project = try makeProject()
        let session = makeSession(id: "s1", provider: .claude, project: project,
                                  modified: now.addingTimeInterval(-60),
                                  user: "Finish the parser",
                                  assistant: "Domain tests pass")
        let source = RecordingHandoffSource(provider: .claude, sessions: [session])
        let git = StubGitWorkspaceProbe()
        let coordinator = ContinuityCoordinator(sources: [source], git: git)
        await coordinator.refresh(
            enabled: true, home: fixtureHome, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected], now: now)

        XCTAssertEqual(git.callCount, 0)
        await coordinator.prepare(sessionID: "s1", target: .codex, now: now)
        XCTAssertEqual(git.callCount, 1)
        XCTAssertEqual(git.lastProject, project)
        XCTAssertEqual(coordinator.draft?.objective, "Finish the parser")
        XCTAssertEqual(coordinator.draft?.previousState, "Domain tests pass")
        XCTAssertNotNil(coordinator.preview)
        XCTAssertEqual(coordinator.preview?.target, .codex)
    }

    @MainActor
    func testDraftChangesRebuildPreviewWithoutRescanning() async throws {
        let project = try makeProject()
        let session = makeSession(id: "s1", provider: .claude, project: project,
                                  modified: now.addingTimeInterval(-60),
                                  user: "obj", assistant: "state")
        let source = RecordingHandoffSource(provider: .claude, sessions: [session])
        let git = StubGitWorkspaceProbe()
        let coordinator = ContinuityCoordinator(sources: [source], git: git)
        await coordinator.refresh(
            enabled: true, home: fixtureHome, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude],
            connectionStates: [.claude: .connected], now: now)
        await coordinator.prepare(sessionID: "s1", target: .codex, now: now)
        let scansBefore = source.callCount
        let gitBefore = git.callCount

        coordinator.updateDraft(
            HandoffDraft(objective: "edited", previousState: "state",
                         userNotes: "note"),
            now: now)

        XCTAssertEqual(source.callCount, scansBefore)
        XCTAssertEqual(git.callCount, gitBefore)
        XCTAssertTrue(coordinator.preview?.markdown.contains("edited") == true)
        XCTAssertTrue(coordinator.preview?.markdown.contains("note") == true)
    }

    @MainActor
    func testPreparingIsFlaggedWhileGitEvidenceLoads() async throws {
        let project = try makeProject()
        let session = makeSession(id: "s1", provider: .claude, project: project,
                                  modified: now.addingTimeInterval(-60))
        let git = SlowGitWorkspaceProbe()
        let coordinator = ContinuityCoordinator(
            sources: [RecordingHandoffSource(provider: .claude, sessions: [session])],
            git: git)
        await coordinator.refresh(
            enabled: true, home: fixtureHome, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude],
            connectionStates: [.claude: .connected], now: now)
        XCTAssertFalse(coordinator.isPreparing)

        let prepared = Task {
            await coordinator.prepare(sessionID: "s1", target: .codex, now: now)
        }
        await git.started()
        XCTAssertTrue(coordinator.isPreparing)
        XCTAssertEqual(coordinator.selectedSessionID, "s1")
        await git.finish()
        await prepared.value

        XCTAssertFalse(coordinator.isPreparing)
        XCTAssertNotNil(coordinator.preview)
    }

    @MainActor
    func testLateDraftEditAfterDismissCannotReopenPreview() async throws {
        let project = try makeProject()
        let session = makeSession(id: "s1", provider: .claude, project: project,
                                  modified: now.addingTimeInterval(-60))
        let coordinator = ContinuityCoordinator(
            sources: [RecordingHandoffSource(provider: .claude, sessions: [session])],
            git: StubGitWorkspaceProbe())
        await coordinator.refresh(
            enabled: true, home: fixtureHome, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude],
            connectionStates: [.claude: .connected], now: now)
        await coordinator.prepare(sessionID: "s1", target: .codex, now: now)
        coordinator.dismissPreview()

        // A text field commits its edit after the preview closed.
        coordinator.updateDraft(
            HandoffDraft(objective: "late", previousState: "", userNotes: ""),
            now: now)

        XCTAssertNil(coordinator.draft)
        XCTAssertNil(coordinator.preview)
    }

    @MainActor
    func testManualPrepareOmitsFabricatedCapacityClaim() async throws {
        let project = try makeProject()
        let session = makeSession(id: "s1", provider: .claude, project: project,
                                  modified: now.addingTimeInterval(-60))
        let coordinator = ContinuityCoordinator(
            sources: [RecordingHandoffSource(provider: .claude, sessions: [session])],
            git: StubGitWorkspaceProbe())
        await coordinator.refresh(
            enabled: true, home: fixtureHome, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude],
            connectionStates: [.claude: .connected], now: now)
        await coordinator.prepare(sessionID: "s1", target: .codex, now: now)

        let markdown = try XCTUnwrap(coordinator.preview?.markdown)
        XCTAssertFalse(markdown.contains("hours available"))
        XCTAssertTrue(markdown.contains("prepared a local handoff from Claude to Codex"))
    }

    @MainActor
    func testSelectingAnotherTargetKeepsDraftEditsAndRetargets() async throws {
        let project = try makeProject()
        let session = makeSession(id: "s1", provider: .claude, project: project,
                                  modified: now.addingTimeInterval(-60))
        let source = RecordingHandoffSource(provider: .claude, sessions: [session])
        let git = StubGitWorkspaceProbe()
        let coordinator = ContinuityCoordinator(sources: [source], git: git)
        await coordinator.refresh(
            enabled: true, home: fixtureHome, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude],
            connectionStates: [.claude: .connected], now: now)
        await coordinator.prepare(sessionID: "s1", target: .codex, now: now)
        coordinator.updateDraft(
            HandoffDraft(objective: "edited", previousState: "state",
                         userNotes: ""),
            now: now)
        let gitBefore = git.callCount

        coordinator.selectTarget(.gemini, now: now)

        XCTAssertEqual(coordinator.selectedTarget, .gemini)
        XCTAssertEqual(coordinator.preview?.target, .gemini)
        XCTAssertEqual(coordinator.draft?.objective, "edited")
        XCTAssertTrue(coordinator.preview?.markdown.contains("edited") == true)
        // Retargeting must not rescan transcripts or re-probe Git.
        XCTAssertEqual(source.callCount, 1)
        XCTAssertEqual(git.callCount, gitBefore)
    }

    @MainActor
    func testClosingPreviewReleasesDraftPackAndEvidence() async throws {
        let project = try makeProject()
        let session = makeSession(id: "s1", provider: .claude, project: project,
                                  modified: now.addingTimeInterval(-60))
        let coordinator = ContinuityCoordinator(
            sources: [RecordingHandoffSource(provider: .claude, sessions: [session])],
            git: StubGitWorkspaceProbe())
        await coordinator.refresh(
            enabled: true, home: fixtureHome, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude],
            connectionStates: [.claude: .connected], now: now)
        await coordinator.prepare(sessionID: "s1", target: .codex, now: now)
        coordinator.dismissPreview()
        XCTAssertNil(coordinator.draft)
        XCTAssertNil(coordinator.preview)
        XCTAssertNil(coordinator.workspaceEvidence)
        if case .ready(let sessions, _) = coordinator.state {
            XCTAssertEqual(sessions.count, 1)
        } else {
            XCTFail("sessions should remain after dismiss")
        }
    }

    @MainActor
    func testTurningFeatureOffClearsSensitiveState() async throws {
        let project = try makeProject()
        let session = makeSession(id: "s1", provider: .claude, project: project,
                                  modified: now.addingTimeInterval(-60))
        let coordinator = ContinuityCoordinator(
            sources: [RecordingHandoffSource(provider: .claude, sessions: [session])],
            git: StubGitWorkspaceProbe())
        await coordinator.refresh(
            enabled: true, home: fixtureHome, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude],
            connectionStates: [.claude: .connected], now: now)
        await coordinator.prepare(sessionID: "s1", target: .codex, now: now)
        coordinator.clearSensitiveState()
        XCTAssertEqual(coordinator.state, .disabled)
        XCTAssertNil(coordinator.draft)
        XCTAssertNil(coordinator.preview)
        XCTAssertNil(coordinator.workspaceEvidence)
    }

    @MainActor
    func testStaleRefreshCannotOverwriteNewerResult() async throws {
        let project = try makeProject()
        let home = fixtureHome!
        let clock = now
        let slow = DelayedHandoffSource(
            provider: .claude,
            sessions: [makeSession(id: "slow", provider: .claude, project: project,
                                   modified: clock.addingTimeInterval(-120))],
            delayNanoseconds: 80_000_000)
        let fast = RecordingHandoffSource(
            provider: .codex,
            sessions: [makeSession(id: "fast", provider: .codex, project: project,
                                   modified: clock.addingTimeInterval(-30))])

        let racing = ContinuityCoordinator(
            sources: [slow, fast], git: StubGitWorkspaceProbe())
        async let a: Void = racing.refresh(
            enabled: true, home: home, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected], now: clock)
        try await Task.sleep(nanoseconds: 15_000_000)
        async let b: Void = racing.refresh(
            enabled: true, home: home, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected],
            now: clock.addingTimeInterval(1))
        _ = await (a, b)

        if case .scanning = racing.state {
            XCTFail("stale generation left state stuck scanning")
        }
    }

    @MainActor
    func testPublishedSummariesNeverIncludeMessageText() async throws {
        let project = try makeProject()
        let secret = "TOP-SECRET-PROMPT-TEXT"
        let session = makeSession(
            id: "s1", provider: .claude, project: project,
            modified: now.addingTimeInterval(-60), user: secret, assistant: secret)
        let coordinator = ContinuityCoordinator(
            sources: [RecordingHandoffSource(provider: .claude, sessions: [session])],
            git: StubGitWorkspaceProbe())
        await coordinator.refresh(
            enabled: true, home: fixtureHome, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude],
            connectionStates: [.claude: .connected], now: now)
        let mirror = String(describing: coordinator.state)
        XCTAssertFalse(mirror.contains(secret))
    }

    // MARK: - Relay

    @MainActor
    func testOpeningAPreviewTracksNothingUntilTheHandoffIsCopied() async throws {
        let store = InMemoryRelayStore()
        let project = try makeProject()
        let coordinator = makeRelayCoordinator(
            store: store,
            sessions: [makeSession(id: "c1", provider: .claude, project: project,
                                   modified: now.addingTimeInterval(-60))])
        await refresh(coordinator, now: now)
        await coordinator.prepare(sessionID: "c1", target: .codex, now: now)

        XCTAssertTrue(coordinator.relays.isEmpty)
        XCTAssertTrue(store.continuityRelayReceipts.isEmpty)

        let pack = try XCTUnwrap(coordinator.preview)
        coordinator.beginRelay(afterCopying: pack, now: now)

        XCTAssertEqual(coordinator.relays.count, 1)
        XCTAssertEqual(store.continuityRelayReceipts.count, 1)
        let receipt = try XCTUnwrap(coordinator.relays.first)
        XCTAssertEqual(receipt.sourceProvider, .claude)
        XCTAssertEqual(receipt.targetProvider, .codex)
        XCTAssertEqual(receipt.status, .awaitingPickup)
        XCTAssertEqual(receipt.projectFingerprint,
                       ContinuityFingerprint.project(project))
        XCTAssertEqual(receipt.gitBaseline?.headSHA, StubGitWorkspaceProbe.headSHA)
    }

    @MainActor
    func testARefreshMatchesTheTargetSessionAndActivatesTheRelay() async throws {
        let store = InMemoryRelayStore()
        let project = try makeProject()
        let claude = makeSession(id: "c1", provider: .claude, project: project,
                                 modified: now.addingTimeInterval(-60))
        let coordinator = makeRelayCoordinator(store: store, sessions: [claude])
        await refresh(coordinator, now: now)
        await coordinator.prepare(sessionID: "c1", target: .codex, now: now)
        coordinator.beginRelay(afterCopying: try XCTUnwrap(coordinator.preview),
                               now: now)
        coordinator.dismissPreview()

        // The Codex session appears after the handoff was copied.
        let later = now.addingTimeInterval(300)
        let codex = makeSession(id: "x1", provider: .codex, project: project,
                                modified: later)
        let updated = ContinuityCoordinator(
            sources: [RecordingHandoffSource(provider: .claude, sessions: [claude]),
                      RecordingHandoffSource(provider: .codex, sessions: [codex])],
            git: StubGitWorkspaceProbe(), relayStore: store)
        await refresh(updated, now: later)

        XCTAssertEqual(updated.relays.first?.status, .active)
        XCTAssertEqual(updated.relays.first?.targetSessionID, "x1")
        XCTAssertEqual(store.continuityRelayReceipts.first?.status, .active)
    }

    @MainActor
    func testReceiptsAreRestoredFromTheStoreOnRelaunch() async throws {
        let store = InMemoryRelayStore()
        store.continuityRelayReceipts = [
            ContinuityRelayReceipt(
                id: "relay-1", sourceProvider: .claude, targetProvider: .codex,
                sourceSessionID: "c1",
                projectFingerprint: "fingerprint", createdAt: now,
                gitBaseline: nil, status: .awaitingPickup),
        ]
        let coordinator = ContinuityCoordinator(
            sources: [], git: StubGitWorkspaceProbe(), relayStore: store)
        XCTAssertEqual(coordinator.relays.map(\.id), ["relay-1"])
    }

    @MainActor
    func testReturnHandoffReversesDirectionAndUsesCurrentGitEvidence() async throws {
        let store = InMemoryRelayStore()
        let project = try makeProject()
        let claude = makeSession(id: "c1", provider: .claude, project: project,
                                 modified: now.addingTimeInterval(-60))
        let git = StubGitWorkspaceProbe()
        let coordinator = ContinuityCoordinator(
            sources: [RecordingHandoffSource(provider: .claude, sessions: [claude])],
            git: git, relayStore: store)
        await refresh(coordinator, now: now)
        await coordinator.prepare(sessionID: "c1", target: .codex, now: now)
        coordinator.beginRelay(afterCopying: try XCTUnwrap(coordinator.preview),
                               now: now)
        coordinator.dismissPreview()

        let later = now.addingTimeInterval(600)
        let codex = makeSession(id: "x1", provider: .codex, project: project,
                                modified: later, user: "keep going",
                                assistant: "added the parser")
        let returning = ContinuityCoordinator(
            sources: [RecordingHandoffSource(provider: .claude, sessions: [claude]),
                      RecordingHandoffSource(provider: .codex, sessions: [codex])],
            git: git, relayStore: store)
        await refresh(returning, now: later)
        let relayID = try XCTUnwrap(returning.relays.first?.id)

        await returning.prepareReturnHandoff(relayID: relayID, now: later)

        let pack = try XCTUnwrap(returning.preview)
        XCTAssertEqual(pack.source, .codex)
        XCTAssertEqual(pack.target, .claude)
        XCTAssertEqual(returning.draft?.objective, "keep going")
        XCTAssertTrue(pack.markdown.contains("## Workspace since handoff"))
        XCTAssertTrue(pack.markdown.contains("Other people and tools may have changed"))
        XCTAssertFalse(pack.markdown.localizedCaseInsensitiveContains("finished the"))

        // Copying the return closes the original relay and tracks the reverse.
        returning.beginRelay(afterCopying: pack, now: later)
        XCTAssertEqual(returning.relays.first(where: { $0.id == relayID })?.status,
                       .completed)
        XCTAssertEqual(
            returning.relays.filter { $0.status == .awaitingPickup }
                .map(\.targetProvider),
            [.claude])
    }

    @MainActor
    func testTurningFeatureOffDropsEveryTrackedHandoff() async throws {
        let store = InMemoryRelayStore()
        let project = try makeProject()
        let coordinator = makeRelayCoordinator(
            store: store,
            sessions: [makeSession(id: "c1", provider: .claude, project: project,
                                   modified: now.addingTimeInterval(-60))])
        await refresh(coordinator, now: now)
        await coordinator.prepare(sessionID: "c1", target: .codex, now: now)
        coordinator.beginRelay(afterCopying: try XCTUnwrap(coordinator.preview),
                               now: now)
        XCTAssertFalse(coordinator.relays.isEmpty)

        coordinator.clearSensitiveState()

        XCTAssertTrue(coordinator.relays.isEmpty)
    }

    @MainActor
    func testStopTrackingRemovesTheReceiptFromStorage() async throws {
        let store = InMemoryRelayStore()
        let project = try makeProject()
        let coordinator = makeRelayCoordinator(
            store: store,
            sessions: [makeSession(id: "c1", provider: .claude, project: project,
                                   modified: now.addingTimeInterval(-60))])
        await refresh(coordinator, now: now)
        await coordinator.prepare(sessionID: "c1", target: .codex, now: now)
        coordinator.beginRelay(afterCopying: try XCTUnwrap(coordinator.preview),
                               now: now)
        let relayID = try XCTUnwrap(coordinator.relays.first?.id)

        coordinator.stopTrackingRelay(relayID: relayID, now: now)

        XCTAssertTrue(coordinator.relays.isEmpty)
        XCTAssertTrue(store.continuityRelayReceipts.isEmpty)
    }

    // MARK: - Helpers

    @MainActor
    private func makeRelayCoordinator(
        store: InMemoryRelayStore, sessions: [HandoffSession]
    ) -> ContinuityCoordinator {
        ContinuityCoordinator(
            sources: [RecordingHandoffSource(provider: .claude, sessions: sessions)],
            git: StubGitWorkspaceProbe(),
            relayStore: store)
    }

    @MainActor
    private func refresh(_ coordinator: ContinuityCoordinator, now: Date) async {
        await coordinator.refresh(
            enabled: true, home: fixtureHome, snapshots: [], forecasts: [:],
            advisor: AdvisorSummary(), enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected], now: now)
    }

    private func makeProject() throws -> URL {
        let url = fixtureHome.appendingPathComponent("project-\(UUID().uuidString)",
                                                     isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeSession(
        id: String,
        provider: ProviderID,
        project: URL,
        modified: Date,
        user: String? = "user",
        assistant: String? = "assistant"
    ) -> HandoffSession {
        HandoffSession(
            id: id,
            provider: provider,
            transcriptURL: project.appendingPathComponent("\(id).jsonl"),
            projectURL: project,
            modifiedAt: modified,
            latestUserText: user,
            latestAssistantText: assistant)
    }
}

// MARK: - Test doubles

final class RecordingHandoffSource: HandoffSessionSource, @unchecked Sendable {
    let provider: ProviderID
    private let sessions: [HandoffSession]
    private let counter = CallCounter()
    var respectSince = false

    var callCount: Int { counter.value }

    init(provider: ProviderID, sessions: [HandoffSession] = []) {
        self.provider = provider
        self.sessions = sessions
    }

    func recentSessions(home: URL, since: Date) async -> [HandoffSession] {
        counter.increment()
        if respectSince {
            return sessions.filter { $0.modifiedAt >= since }
        }
        return sessions
    }
}

final class StubGitWorkspaceProbe: GitWorkspaceProbing, @unchecked Sendable {
    static let headSHA = String(repeating: "a", count: 40)

    private let counter = CallCounter()
    private let projectBox = ProjectBox()

    var callCount: Int { counter.value }
    var lastProject: URL? { projectBox.value }

    func evidence(for projectURL: URL) async -> WorkspaceEvidence {
        counter.increment()
        projectBox.value = projectURL
        return WorkspaceEvidence(
            branch: "main",
            statusLines: ["M file.swift"],
            diffStat: "1 file changed",
            lastCommitSubject: "feat: test",
            unavailableReason: nil,
            headSHA: Self.headSHA)
    }
}

final class InMemoryRelayStore: ContinuityRelayStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ContinuityRelayReceipt] = []

    var continuityRelayReceipts: [ContinuityRelayReceipt] {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

struct DelayedHandoffSource: HandoffSessionSource {
    let provider: ProviderID
    let sessions: [HandoffSession]
    let delayNanoseconds: UInt64

    func recentSessions(home: URL, since: Date) async -> [HandoffSession] {
        try? await Task.sleep(nanoseconds: delayNanoseconds)
        return sessions
    }
}

/// Synchronous counter so NSLock is never called from an async function body.
/// Holds `evidence(for:)` open so a test can observe the preparing state.
actor SlowGitWorkspaceProbe: GitWorkspaceProbing {
    private var startedContinuations: [CheckedContinuation<Void, Never>] = []
    private var didStart = false
    private var release: CheckedContinuation<Void, Never>?

    func evidence(for projectURL: URL) async -> WorkspaceEvidence {
        didStart = true
        startedContinuations.forEach { $0.resume() }
        startedContinuations = []
        await withCheckedContinuation { release = $0 }
        return WorkspaceEvidence(
            branch: "main", statusLines: [], diffStat: nil,
            lastCommitSubject: "feat: test", unavailableReason: nil)
    }

    func started() async {
        guard !didStart else { return }
        await withCheckedContinuation { startedContinuations.append($0) }
    }

    func finish() {
        release?.resume()
        release = nil
    }
}

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int {
        lock.lock(); defer { lock.unlock() }
        return count
    }
    func increment() {
        lock.lock(); count += 1; lock.unlock()
    }
}

private final class ProjectBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: URL?
    var value: URL? {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
