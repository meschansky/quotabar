import XCTest
@testable import QuotaBar

final class CodexHandoffSessionSourceTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_840_000)
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-codex-home-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    func testExtractsUserAndAssistantFromRolloutEnvelope() async throws {
        let project = try makeProjectDirectory(named: "fixture-project")
        let sessionURL = try writeRollout(
            relative: ".codex/sessions/2026/08/04/rollout-fixture.jsonl",
            records: [
                """
                {"timestamp":"2026-08-04T08:00:00Z","type":"turn_context","payload":{"cwd":"\(project.path)"}}
                """,
                """
                {"timestamp":"2026-08-04T08:01:00Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Finish the parser"}]}}
                """,
                """
                {"timestamp":"2026-08-04T08:02:00Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"The domain tests pass."}]}}
                """,
            ],
            modifiedAt: now.addingTimeInterval(-90))

        let sessions = await CodexHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))

        XCTAssertEqual(sessions.count, 1)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.provider, .codex)
        XCTAssertEqual(session.projectURL.standardizedFileURL, project.standardizedFileURL)
        XCTAssertEqual(session.latestUserText, "Finish the parser")
        XCTAssertEqual(session.latestAssistantText, "The domain tests pass.")
        XCTAssertEqual(session.transcriptURL.standardizedFileURL,
                       sessionURL.standardizedFileURL)
        XCTAssertEqual(session.id.count, 64)
    }

    func testIgnoresNonMessagePayloadsAndToolShapes() async throws {
        let project = try makeProjectDirectory(named: "tools")
        try writeRollout(
            relative: ".codex/sessions/2026/08/04/rollout-tools.jsonl",
            records: [
                """
                {"timestamp":"2026-08-04T08:00:00Z","type":"turn_context","payload":{"cwd":"\(project.path)"}}
                """,
                """
                {"timestamp":"2026-08-04T08:01:00Z","type":"response_item","payload":{"type":"function_call","name":"bash","arguments":"SECRET=no"}}
                """,
                """
                {"timestamp":"2026-08-04T08:01:30Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Continue"}]}}
                """,
                """
                {"timestamp":"2026-08-04T08:02:00Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Done."},{"type":"reasoning","text":"internal"}]}}
                """,
            ],
            modifiedAt: now.addingTimeInterval(-60))

        let sessions = await CodexHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.latestUserText, "Continue")
        XCTAssertEqual(session.latestAssistantText, "Done.")
        XCTAssertFalse(session.latestAssistantText?.contains("SECRET") == true)
        XCTAssertFalse(session.latestAssistantText?.contains("internal") == true)
    }

    func testCharacterCapIsApplied() async throws {
        let project = try makeProjectDirectory(named: "cap")
        let long = String(repeating: "b", count: ContinuityLimits.excerptCharacters + 40)
        try writeRollout(
            relative: ".codex/sessions/2026/08/04/rollout-cap.jsonl",
            records: [
                """
                {"timestamp":"2026-08-04T08:00:00Z","type":"turn_context","payload":{"cwd":"\(project.path)"}}
                """,
                """
                {"timestamp":"2026-08-04T08:01:00Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"\(long)"}]}}
                """,
                """
                {"timestamp":"2026-08-04T08:02:00Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"\(long)"}]}}
                """,
            ],
            modifiedAt: now.addingTimeInterval(-30))

        let sessions = await CodexHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.latestUserText?.count, ContinuityLimits.excerptCharacters)
        XCTAssertEqual(session.latestAssistantText?.count, ContinuityLimits.excerptCharacters)
    }

    func testMissingProjectDirectoryRejectsSession() async throws {
        try writeRollout(
            relative: ".codex/sessions/2026/08/04/rollout-missing.jsonl",
            records: [
                """
                {"timestamp":"2026-08-04T08:00:00Z","type":"turn_context","payload":{"cwd":"/tmp/missing-\(UUID().uuidString)"}}
                """,
                """
                {"timestamp":"2026-08-04T08:01:00Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"hi"}]}}
                """,
            ],
            modifiedAt: now.addingTimeInterval(-30))

        let sessions = await CodexHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        XCTAssertEqual(sessions, [])
    }

    func testNonRolloutJsonlIsIgnored() async throws {
        let project = try makeProjectDirectory(named: "ignore")
        try writeRollout(
            relative: ".codex/sessions/2026/08/04/notes.jsonl",
            records: [
                """
                {"timestamp":"2026-08-04T08:00:00Z","type":"turn_context","payload":{"cwd":"\(project.path)"}}
                """,
            ],
            modifiedAt: now.addingTimeInterval(-30))

        let sessions = await CodexHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        XCTAssertEqual(sessions, [])
    }

    func testTwentyFileCeilingAndHorizonFilter() async throws {
        let project = try makeProjectDirectory(named: "many")
        for index in 0..<25 {
            try writeRollout(
                relative: ".codex/sessions/2026/08/04/rollout-\(index).jsonl",
                records: [
                    """
                    {"timestamp":"2026-08-04T08:00:00Z","type":"turn_context","payload":{"cwd":"\(project.path)"}}
                    """,
                    """
                    {"timestamp":"2026-08-04T08:01:00Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"user-\(index)"}]}}
                    """,
                ],
                modifiedAt: now.addingTimeInterval(TimeInterval(-3_600 + index)))
        }
        // One beyond the 24h horizon.
        try writeRollout(
            relative: ".codex/sessions/2026/08/03/rollout-stale.jsonl",
            records: [
                """
                {"timestamp":"2026-08-03T08:00:00Z","type":"turn_context","payload":{"cwd":"\(project.path)"}}
                """,
                """
                {"timestamp":"2026-08-03T08:01:00Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"stale"}]}}
                """,
            ],
            modifiedAt: now.addingTimeInterval(-(ContinuityLimits.manualSessionHorizon + 120)))

        let sessions = await CodexHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        XCTAssertEqual(sessions.count, ContinuityLimits.candidateFilesPerSource)
        XCTAssertEqual(sessions.first?.latestUserText, "user-24")
        XCTAssertFalse(sessions.contains { $0.latestUserText == "stale" })
        XCTAssertFalse(sessions.contains { $0.latestUserText == "user-0" })
    }

    func testMissingRootReturnsEmpty() async {
        let sessions = await CodexHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        XCTAssertEqual(sessions, [])
    }

    func testMalformedLinesAreTolerated() async throws {
        let project = try makeProjectDirectory(named: "mal")
        try writeRollout(
            relative: ".codex/sessions/2026/08/04/rollout-mal.jsonl",
            records: [
                "not-json",
                """
                {"timestamp":"2026-08-04T08:00:00Z","type":"turn_context","payload":{"cwd":"\(project.path)"}}
                """,
                "{broken",
                """
                {"timestamp":"2026-08-04T08:01:00Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"recovered"}]}}
                """,
            ],
            modifiedAt: now.addingTimeInterval(-45))

        let sessions = await CodexHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        XCTAssertEqual(sessions.first?.latestUserText, "recovered")
    }

    // MARK: - Helpers

    private func makeProjectDirectory(named name: String) throws -> URL {
        let url = home.appendingPathComponent("tmp/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func writeRollout(
        relative: String,
        records: [String],
        modifiedAt: Date
    ) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let body = records.joined(separator: "\n") + "\n"
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: modifiedAt], ofItemAtPath: url.path)
        return url
    }
}
