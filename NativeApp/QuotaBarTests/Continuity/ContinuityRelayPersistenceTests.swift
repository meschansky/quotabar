import XCTest
@testable import QuotaBar

final class ContinuityRelayPersistenceTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!
    private let now = Date(timeIntervalSince1970: 1_785_840_000)

    override func setUpWithError() throws {
        suiteName = "quotabar.relay.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testReceiptsSurviveARelaunch() throws {
        let store = SettingsStore(defaults: defaults)
        store.continuityEnabled = true
        store.continuityRelayReceipts = [makeReceipt()]

        let relaunched = SettingsStore(defaults: UserDefaults(suiteName: suiteName)!)
        XCTAssertEqual(relaunched.continuityRelayReceipts.map(\.id), ["relay-1"])
        XCTAssertEqual(relaunched.continuityRelayReceipts.first?.status,
                       .awaitingPickup)
    }

    func testRelayStorageIsInertWhileContinuityIsOff() throws {
        let store = SettingsStore(defaults: defaults)
        store.continuityRelayReceipts = [makeReceipt()]

        XCTAssertTrue(store.continuityRelayReceipts.isEmpty)
        XCTAssertNil(defaults.data(forKey: "continuityRelayReceipts"))
    }

    func testOptingOutDeletesEveryReceipt() throws {
        let store = SettingsStore(defaults: defaults)
        store.continuityEnabled = true
        store.continuityRelayReceipts = [makeReceipt()]
        XCTAssertNotNil(defaults.data(forKey: "continuityRelayReceipts"))

        store.continuityEnabled = false

        XCTAssertNil(defaults.data(forKey: "continuityRelayReceipts"))
        store.continuityEnabled = true
        XCTAssertTrue(store.continuityRelayReceipts.isEmpty)
    }

    func testCorruptStoredValueFallsBackToNoReceipts() throws {
        let store = SettingsStore(defaults: defaults)
        store.continuityEnabled = true
        defaults.set(Data("not json".utf8), forKey: "continuityRelayReceipts")

        XCTAssertTrue(store.continuityRelayReceipts.isEmpty)
    }

    /// The stored form is the privacy contract: metadata only.
    func testStoredJSONCarriesNoPathTranscriptOrHandoffContent() throws {
        let store = SettingsStore(defaults: defaults)
        store.continuityEnabled = true
        let receipt = ContinuityRelayReceipt(
            id: "relay-1",
            sourceProvider: .claude,
            targetProvider: .codex,
            sourceSessionID: ContinuityFingerprint.make(["c1"]),
            targetSessionID: ContinuityFingerprint.make(["x1"]),
            projectFingerprint: ContinuityFingerprint.project(
                URL(fileURLWithPath: "/Users/someone/Developer/secret-repo")),
            createdAt: now,
            gitBaseline: ContinuityGitBaseline(evidence: WorkspaceEvidence(
                branch: "main",
                statusLines: ["M Secrets.swift"],
                diffStat: "Secrets.swift | 3 +++",
                lastCommitSubject: "feat: add the thing",
                unavailableReason: nil,
                headSHA: String(repeating: "a", count: 40))),
            status: .active)
        store.continuityRelayReceipts = [receipt]

        let data = try XCTUnwrap(defaults.data(forKey: "continuityRelayReceipts"))
        let json = String(decoding: data, as: UTF8.self)

        for leak in ["secret-repo", "Users", "someone", "Secrets.swift",
                     "feat: add the thing", "diffStat", "3 +++"] {
            XCTAssertFalse(json.contains(leak), "relay storage leaked \(leak)")
        }
        XCTAssertTrue(json.contains("statusDigest"))
    }

    func testDiagnosticsExportCarriesNoRelayContent() throws {
        let store = SettingsStore(defaults: defaults)
        store.continuityEnabled = true
        store.continuityRelayReceipts = [makeReceipt()]

        let exporter = DiagnosticsExporter()
        let report = exporter.makeReport(snapshots: [], settings: store,
                                         historySampleCount: 0, now: now)
        let text = String(decoding: try exporter.json(for: report), as: UTF8.self)

        XCTAssertFalse(text.contains("relay-1"))
        XCTAssertFalse(text.localizedCaseInsensitiveContains("relay"))
        XCTAssertFalse(text.contains("projectFingerprint"))
    }

    private func makeReceipt() -> ContinuityRelayReceipt {
        ContinuityRelayReceipt(
            id: "relay-1",
            sourceProvider: .claude,
            targetProvider: .codex,
            sourceSessionID: "c1",
            projectFingerprint: ContinuityFingerprint.make(["project", "/tmp/repo"]),
            createdAt: now,
            gitBaseline: nil,
            status: .awaitingPickup)
    }
}
