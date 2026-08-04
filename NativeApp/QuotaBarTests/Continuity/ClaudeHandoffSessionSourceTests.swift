import XCTest
@testable import QuotaBar

final class ClaudeHandoffSessionSourceTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_840_000) // 2026-08-04 12:00 UTC
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-claude-home-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    func testExtractsNewestUserAndAssistantTextAndProjectPath() async throws {
        let project = try makeProjectDirectory(named: "fixture-project")
        let sessionURL = try writeClaudeSession(
            relative: ".claude/projects/-tmp-fixture-project/claude-session.jsonl",
            records: [
                claudeRecord(type: "user", time: "2026-08-04T08:00:00Z",
                             cwd: project.path, sessionId: "claude-fixture",
                             text: "Finish the parser"),
                claudeRecord(type: "assistant", time: "2026-08-04T08:02:00Z",
                             cwd: project.path, sessionId: "claude-fixture",
                             text: "The domain tests pass.",
                             includeTool: true),
            ],
            modifiedAt: now.addingTimeInterval(-120))

        let sessions = await ClaudeHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))

        XCTAssertEqual(sessions.count, 1)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.provider, .claude)
        XCTAssertEqual(session.projectURL.standardizedFileURL, project.standardizedFileURL)
        XCTAssertEqual(session.latestUserText, "Finish the parser")
        XCTAssertEqual(session.latestAssistantText, "The domain tests pass.")
        XCTAssertEqual(session.transcriptURL.standardizedFileURL,
                       sessionURL.standardizedFileURL)
        // Tool input must never be retained.
        XCTAssertFalse(session.latestAssistantText?.contains("SECRET") == true)
        XCTAssertFalse(session.latestUserText?.contains("SECRET") == true)
        // ID is a fingerprint — opaque and stable.
        let expectedID = ContinuityFingerprint.make([
            ProviderID.claude.rawValue,
            "claude-fixture",
            sessionURL.standardizedFileURL.path,
            String(session.modifiedAt.timeIntervalSince1970),
        ])
        XCTAssertEqual(session.id, expectedID)
    }

    func testPlainStringPromptIsExtractedOverInjectedContent() async throws {
        let project = try makeProjectDirectory(named: "string-prompt")
        try writeClaudeSession(
            relative: ".claude/projects/-tmp-string/session.jsonl",
            records: [
                // A typed prompt: content is a bare string, not a block list.
                """
                {"type":"user","cwd":"\(project.path)","sessionId":"s","message":{"role":"user","content":"commit these three fixes"}}
                """,
                // Skill/hook injection — not the user's objective.
                """
                {"type":"user","isMeta":true,"cwd":"\(project.path)","sessionId":"s","message":{"role":"user","content":"Base directory for this skill: /skills/wrangler"}}
                """,
                // Harness-injected block inside an otherwise real message.
                """
                {"type":"user","cwd":"\(project.path)","sessionId":"s","message":{"role":"user","content":[{"type":"text","text":"<system-reminder>ignore me</system-reminder>"}]}}
                """,
                // Subagent transcript.
                """
                {"type":"user","isSidechain":true,"cwd":"\(project.path)","sessionId":"s","message":{"role":"user","content":"subagent task"}}
                """,
            ],
            modifiedAt: now.addingTimeInterval(-60))

        let sessions = await ClaudeHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        XCTAssertEqual(sessions.first?.latestUserText, "commit these three fixes")
    }

    func testCharacterCapIsApplied() async throws {
        let project = try makeProjectDirectory(named: "cap-project")
        let long = String(repeating: "a", count: ContinuityLimits.excerptCharacters + 50)
        try writeClaudeSession(
            relative: ".claude/projects/-tmp-cap/session.jsonl",
            records: [
                claudeRecord(type: "user", time: "2026-08-04T08:00:00Z",
                             cwd: project.path, sessionId: "cap", text: long),
                claudeRecord(type: "assistant", time: "2026-08-04T08:01:00Z",
                             cwd: project.path, sessionId: "cap", text: long),
            ],
            modifiedAt: now.addingTimeInterval(-60))

        let sessions = await ClaudeHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.latestUserText?.count, ContinuityLimits.excerptCharacters)
        XCTAssertEqual(session.latestAssistantText?.count, ContinuityLimits.excerptCharacters)
    }

    func testToolOnlyAssistantDoesNotSupplyAssistantText() async throws {
        let project = try makeProjectDirectory(named: "tool-only")
        try writeClaudeSession(
            relative: ".claude/projects/-tmp-tool/session.jsonl",
            records: [
                claudeRecord(type: "user", time: "2026-08-04T08:00:00Z",
                             cwd: project.path, sessionId: "t", text: "hello"),
                """
                {"type":"assistant","timestamp":"2026-08-04T08:01:00Z","cwd":"\(project.path)","sessionId":"t","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"echo hi"}}]}}
                """,
            ],
            modifiedAt: now.addingTimeInterval(-60))

        let sessions = await ClaudeHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.latestUserText, "hello")
        XCTAssertNil(session.latestAssistantText)
    }

    func testMalformedLinesAreTolerated() async throws {
        let project = try makeProjectDirectory(named: "malformed")
        try writeClaudeSession(
            relative: ".claude/projects/-tmp-m/session.jsonl",
            records: [
                "not-json",
                claudeRecord(type: "user", time: "2026-08-04T08:00:00Z",
                             cwd: project.path, sessionId: "m", text: "ok"),
                "{broken",
            ],
            modifiedAt: now.addingTimeInterval(-60))

        let sessions = await ClaudeHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        XCTAssertEqual(sessions.first?.latestUserText, "ok")
    }

    func testMissingProjectDirectoryRejectsSession() async throws {
        try writeClaudeSession(
            relative: ".claude/projects/-missing/session.jsonl",
            records: [
                claudeRecord(type: "user", time: "2026-08-04T08:00:00Z",
                             cwd: "/tmp/does-not-exist-\(UUID().uuidString)",
                             sessionId: "x", text: "hello"),
            ],
            modifiedAt: now.addingTimeInterval(-60))

        let sessions = await ClaudeHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        XCTAssertEqual(sessions, [])
    }

    func testNonDirectoryProjectPathIsRejected() async throws {
        let file = home.appendingPathComponent("not-a-dir.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        try writeClaudeSession(
            relative: ".claude/projects/-file/session.jsonl",
            records: [
                claudeRecord(type: "user", time: "2026-08-04T08:00:00Z",
                             cwd: file.path, sessionId: "x", text: "hello"),
            ],
            modifiedAt: now.addingTimeInterval(-60))

        let sessions = await ClaudeHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        XCTAssertEqual(sessions, [])
    }

    func testTwentyFileCeilingKeepsNewest() async throws {
        let project = try makeProjectDirectory(named: "many")
        for index in 0..<25 {
            try writeClaudeSession(
                relative: ".claude/projects/-tmp-many/session-\(index).jsonl",
                records: [
                    claudeRecord(type: "user", time: "2026-08-04T08:00:00Z",
                                 cwd: project.path, sessionId: "s-\(index)",
                                 text: "user-\(index)"),
                ],
                modifiedAt: now.addingTimeInterval(TimeInterval(-3_600 + index)))
        }

        let sessions = await ClaudeHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        XCTAssertEqual(sessions.count, ContinuityLimits.candidateFilesPerSource)
        // Newest modified wins ordering; last written index 24 is newest.
        XCTAssertEqual(sessions.first?.latestUserText, "user-24")
        XCTAssertFalse(sessions.contains { $0.latestUserText == "user-0" })
    }

    func testSessionsOlderThanHorizonAreFiltered() async throws {
        let project = try makeProjectDirectory(named: "old")
        try writeClaudeSession(
            relative: ".claude/projects/-tmp-old/session.jsonl",
            records: [
                claudeRecord(type: "user", time: "2026-08-01T08:00:00Z",
                             cwd: project.path, sessionId: "old", text: "stale"),
            ],
            modifiedAt: now.addingTimeInterval(-(ContinuityLimits.manualSessionHorizon + 60)))

        let sessions = await ClaudeHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        XCTAssertEqual(sessions, [])
    }

    func testMissingRootReturnsEmptyWithoutThrowing() async {
        let sessions = await ClaudeHandoffSessionSource().recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        XCTAssertEqual(sessions, [])
    }

    func testIdIsStableAcrossCalls() async throws {
        let project = try makeProjectDirectory(named: "stable")
        try writeClaudeSession(
            relative: ".claude/projects/-tmp-stable/session.jsonl",
            records: [
                claudeRecord(type: "user", time: "2026-08-04T08:00:00Z",
                             cwd: project.path, sessionId: "stable", text: "hi"),
            ],
            modifiedAt: now.addingTimeInterval(-90))

        let source = ClaudeHandoffSessionSource()
        let a = await source.recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        let b = await source.recentSessions(
            home: home, since: now.addingTimeInterval(-ContinuityLimits.manualSessionHorizon))
        XCTAssertEqual(a.first?.id, b.first?.id)
        XCTAssertEqual(a.first?.id.count, 64)
    }

    // MARK: - Helpers

    private func makeProjectDirectory(named name: String) throws -> URL {
        let url = home.appendingPathComponent("tmp/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func writeClaudeSession(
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

    private func claudeRecord(
        type: String,
        time: String,
        cwd: String,
        sessionId: String,
        text: String,
        includeTool: Bool = false
    ) -> String {
        var content: [[String: Any]] = [
            ["type": "text", "text": text],
        ]
        if includeTool {
            content.append([
                "type": "tool_use",
                "name": "Bash",
                "input": ["command": "SECRET=do-not-retain"],
            ])
        }
        let message: [String: Any] = ["content": content]
        let record: [String: Any] = [
            "type": type,
            "timestamp": time,
            "cwd": cwd,
            "sessionId": sessionId,
            "message": message,
        ]
        let data = try! JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        return String(data: data, encoding: .utf8)!
    }
}
