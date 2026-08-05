import XCTest
@testable import QuotaBar

final class ContinuityRelayEngineTests: XCTestCase {

    private let engine = ContinuityRelayEngine()
    private let now = Date(timeIntervalSince1970: 1_785_840_000)
    private let project = ContinuityFingerprint.make(["project", "/tmp/repo"])
    private let otherProject = ContinuityFingerprint.make(["project", "/tmp/other"])

    // MARK: - Matching

    func testASingleMatchingSessionActivatesTheRelay() {
        let receipt = makeReceipt()
        let session = makeSession(id: "x1", provider: .codex,
                                  modified: now.addingTimeInterval(60))

        let result = engine.reconcile(
            receipts: [receipt], sessions: [session],
            providersWithCapacity: [], now: now.addingTimeInterval(120))

        XCTAssertEqual(result.first?.status, .active)
        XCTAssertEqual(result.first?.targetSessionID, "x1")
        XCTAssertEqual(result.first?.lastActivityAt, session.modifiedAt)
        XCTAssertNotNil(result.first?.pickedUpAt)
    }

    func testSessionsOlderThanTheHandoffAreNotAPickup() {
        let receipt = makeReceipt()
        let session = makeSession(id: "x1", provider: .codex,
                                  modified: now.addingTimeInterval(-60))

        let result = engine.reconcile(
            receipts: [receipt], sessions: [session],
            providersWithCapacity: [], now: now.addingTimeInterval(120))

        XCTAssertEqual(result.first?.status, .awaitingPickup)
        XCTAssertNil(result.first?.targetSessionID)
    }

    func testTheWrongProviderIsNeverAPickup() {
        let receipt = makeReceipt()
        let session = makeSession(id: "g1", provider: .gemini,
                                  modified: now.addingTimeInterval(60))

        let result = engine.reconcile(
            receipts: [receipt], sessions: [session],
            providersWithCapacity: [], now: now.addingTimeInterval(120))

        XCTAssertEqual(result.first?.status, .awaitingPickup)
    }

    func testAnotherProjectIsNeverAPickup() {
        let receipt = makeReceipt()
        let session = makeSession(id: "x1", provider: .codex,
                                  modified: now.addingTimeInterval(60),
                                  project: otherProject)

        let result = engine.reconcile(
            receipts: [receipt], sessions: [session],
            providersWithCapacity: [], now: now.addingTimeInterval(120))

        XCTAssertEqual(result.first?.status, .awaitingPickup)
    }

    func testASessionWithNoMessageContentIsNotAPickup() {
        let receipt = makeReceipt()
        let session = HandoffSessionSummary(
            id: "x1", provider: .codex, projectName: "repo",
            modifiedAt: now.addingTimeInterval(60),
            hasUserText: false, hasAssistantText: false,
            projectFingerprint: project)

        let result = engine.reconcile(
            receipts: [receipt], sessions: [session],
            providersWithCapacity: [], now: now.addingTimeInterval(120))

        XCTAssertEqual(result.first?.status, .awaitingPickup)
    }

    func testTheSourceSessionCannotClaimItsOwnHandoff() {
        var receipt = makeReceipt()
        receipt = ContinuityRelayReceipt(
            id: receipt.id, sourceProvider: .codex, targetProvider: .codex,
            sourceSessionID: "same", projectFingerprint: project,
            createdAt: now, gitBaseline: nil, status: .awaitingPickup)
        let session = makeSession(id: "same", provider: .codex,
                                  modified: now.addingTimeInterval(60))

        let result = engine.reconcile(
            receipts: [receipt], sessions: [session],
            providersWithCapacity: [], now: now.addingTimeInterval(120))

        XCTAssertEqual(result.first?.status, .awaitingPickup)
    }

    func testTwoCandidatesAskInsteadOfGuessing() {
        let receipt = makeReceipt()
        let sessions = [
            makeSession(id: "x1", provider: .codex, modified: now.addingTimeInterval(60)),
            makeSession(id: "x2", provider: .codex, modified: now.addingTimeInterval(90)),
        ]

        let result = engine.reconcile(
            receipts: [receipt], sessions: sessions,
            providersWithCapacity: [], now: now.addingTimeInterval(120))

        XCTAssertEqual(result.first?.status, .needsConfirmation)
        XCTAssertEqual(result.first?.candidateSessionIDs, ["x2", "x1"])
        XCTAssertNil(result.first?.targetSessionID)
    }

    func testConfirmingACandidateActivatesTheRelay() {
        let receipt = makeReceipt()
        let sessions = [
            makeSession(id: "x1", provider: .codex, modified: now.addingTimeInterval(60)),
            makeSession(id: "x2", provider: .codex, modified: now.addingTimeInterval(90)),
        ]
        let ambiguous = engine.reconcile(
            receipts: [receipt], sessions: sessions,
            providersWithCapacity: [], now: now.addingTimeInterval(120))

        let confirmed = engine.confirm(
            relayID: receipt.id, sessionID: "x1", in: ambiguous,
            sessions: sessions, now: now.addingTimeInterval(130))

        XCTAssertEqual(confirmed.first?.status, .active)
        XCTAssertEqual(confirmed.first?.targetSessionID, "x1")
        XCTAssertTrue(confirmed.first?.candidateSessionIDs.isEmpty == true)
    }

    func testARejectedSessionIsNeverOfferedAgain() {
        let receipt = makeReceipt()
        let sessions = [
            makeSession(id: "x1", provider: .codex, modified: now.addingTimeInterval(60)),
            makeSession(id: "x2", provider: .codex, modified: now.addingTimeInterval(90)),
        ]
        let ambiguous = engine.reconcile(
            receipts: [receipt], sessions: sessions,
            providersWithCapacity: [], now: now.addingTimeInterval(120))

        let rejected = engine.reject(relayID: receipt.id, sessionID: "x2",
                                     in: ambiguous)
        let reconciled = engine.reconcile(
            receipts: rejected, sessions: sessions,
            providersWithCapacity: [], now: now.addingTimeInterval(200))

        XCTAssertEqual(reconciled.first?.status, .active)
        XCTAssertEqual(reconciled.first?.targetSessionID, "x1")
    }

    func testOneSessionCannotBeClaimedByTwoRelays() {
        let first = makeReceipt(id: "r1")
        let second = makeReceipt(id: "r2")
        let session = makeSession(id: "x1", provider: .codex,
                                  modified: now.addingTimeInterval(60))

        let result = engine.reconcile(
            receipts: [first, second], sessions: [session],
            providersWithCapacity: [], now: now.addingTimeInterval(120))

        XCTAssertEqual(result.filter { $0.targetSessionID == "x1" }.count, 1)
    }

    // MARK: - Return

    func testReturnIsOfferedOnlyWhenTheOriginalProviderHasCapacity() {
        let receipt = makeReceipt()
        let session = makeSession(id: "x1", provider: .codex,
                                  modified: now.addingTimeInterval(60))
        let active = engine.reconcile(
            receipts: [receipt], sessions: [session],
            providersWithCapacity: [], now: now.addingTimeInterval(120))
        XCTAssertEqual(active.first?.status, .active)

        let recovered = engine.reconcile(
            receipts: active, sessions: [session],
            providersWithCapacity: [.claude], now: now.addingTimeInterval(200))
        XCTAssertEqual(recovered.first?.status, .returnAvailable)

        let spentAgain = engine.reconcile(
            receipts: recovered, sessions: [session],
            providersWithCapacity: [], now: now.addingTimeInterval(300))
        XCTAssertEqual(spentAgain.first?.status, .active)
    }

    func testCompletedReceiptsAreNeverRematched() {
        let receipt = makeReceipt()
        let session = makeSession(id: "x1", provider: .codex,
                                  modified: now.addingTimeInterval(60))
        let completed = engine.complete(relayID: receipt.id, in: [receipt])

        let result = engine.reconcile(
            receipts: completed, sessions: [session],
            providersWithCapacity: [.claude], now: now.addingTimeInterval(120))

        XCTAssertEqual(result.first?.status, .completed)
        XCTAssertNil(result.first?.targetSessionID)
    }

    func testStopTrackingRemovesTheReceipt() {
        let receipt = makeReceipt()
        XCTAssertTrue(engine.stopTracking(relayID: receipt.id, in: [receipt]).isEmpty)
    }

    // MARK: - Pruning

    func testUnfinishedReceiptsExpireAfterSevenDays() {
        let stale = makeReceipt(id: "old", createdAt: now)
        let fresh = makeReceipt(
            id: "new", createdAt: now.addingTimeInterval(ContinuityLimits.relayExpiry))

        let pruned = ContinuityRelayEngine.prune(
            [stale, fresh],
            now: now.addingTimeInterval(ContinuityLimits.relayExpiry + 60))

        XCTAssertEqual(pruned.map(\.id), ["new"])
    }

    func testAtMostTenReceiptsSurvive() {
        let receipts = (0..<15).map {
            makeReceipt(id: "r\($0)",
                        createdAt: now.addingTimeInterval(Double($0)))
        }
        let pruned = ContinuityRelayEngine.prune(receipts,
                                                 now: now.addingTimeInterval(100))
        XCTAssertEqual(pruned.count, ContinuityLimits.relayReceiptLimit)
        XCTAssertEqual(pruned.first?.id, "r14")
    }

    // MARK: - Fingerprints

    func testProjectFingerprintIsStableAndPathFree() {
        let a = ContinuityFingerprint.project(
            URL(fileURLWithPath: "/tmp/repo", isDirectory: true))
        let b = ContinuityFingerprint.project(
            URL(fileURLWithPath: "/tmp/repo/", isDirectory: true))
        let other = ContinuityFingerprint.project(
            URL(fileURLWithPath: "/tmp/repo2", isDirectory: true))

        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, other)
        XCTAssertFalse(a.contains("repo"))
        XCTAssertFalse(a.contains("tmp"))
    }

    // MARK: - Helpers

    private func makeReceipt(
        id: String = "relay-1", createdAt: Date? = nil
    ) -> ContinuityRelayReceipt {
        ContinuityRelayReceipt(
            id: id,
            sourceProvider: .claude,
            targetProvider: .codex,
            sourceSessionID: "c1",
            projectFingerprint: project,
            createdAt: createdAt ?? now,
            gitBaseline: nil,
            status: .awaitingPickup)
    }

    private func makeSession(
        id: String, provider: ProviderID, modified: Date, project: String? = nil
    ) -> HandoffSessionSummary {
        HandoffSessionSummary(
            id: id, provider: provider, projectName: "repo",
            modifiedAt: modified, hasUserText: true, hasAssistantText: true,
            projectFingerprint: project ?? self.project)
    }
}
