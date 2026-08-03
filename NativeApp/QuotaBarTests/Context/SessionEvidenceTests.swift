import XCTest
@testable import QuotaBar

final class SessionEvidenceTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("quotabar-evidence-\(UUID().uuidString)")
        let session = root.appendingPathComponent("-Users-someone-demo")
        try FileManager.default.createDirectory(
            at: session, withIntermediateDirectories: true)

        // Two assistant turns: the first carries the startup cost.
        let lines = [
            #"{"type":"assistant","timestamp":"2026-08-01T09:00:00.000Z","message":{"usage":{"input_tokens":2,"cache_creation_input_tokens":41715,"cache_read_input_tokens":29037},"content":[{"type":"tool_use","name":"mcp__drawio__open"}]}}"#,
            #"{"type":"assistant","timestamp":"2026-08-01T09:05:00.000Z","message":{"usage":{"input_tokens":9,"cache_creation_input_tokens":0,"cache_read_input_tokens":70752},"content":[{"type":"tool_use","name":"Bash"},{"type":"tool_use","name":"mcp__drawio__save"}]}}"#,
            "not json at all",
        ].joined(separator: "\n")
        try lines.write(to: session.appendingPathComponent("a.jsonl"),
                        atomically: true, encoding: .utf8)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    func testMeasuresStartupFromTheFirstTurn() async {
        let summary = await SessionEvidence().scan(projectsRoot: root, since: nil)
        XCTAssertEqual(summary.measured?.tokens, 70_752) // 41,715 + 29,037
    }

    /// MCP tools are namespaced `mcp__<server>__<tool>`, so a server's usage
    /// is exact rather than inferred.
    func testAttributesToolCallsToTheirMCPServer() async {
        let summary = await SessionEvidence().scan(projectsRoot: root, since: nil)
        XCTAssertEqual(summary.callCounts["mcp:drawio"], 2)
        XCTAssertEqual(summary.callCounts["Bash"], 1)
    }

    func testRecordsLastUsed() async {
        let summary = await SessionEvidence().scan(projectsRoot: root, since: nil)
        XCTAssertEqual(summary.lastUsed["mcp:drawio"],
                       ISO8601.date(from: "2026-08-01T09:05:00.000Z"))
    }

    /// A corrupt line must not abort the scan.
    func testSkipsUnparseableLines() async {
        let summary = await SessionEvidence().scan(projectsRoot: root, since: nil)
        XCTAssertEqual(summary.linesSkipped, 1)
        XCTAssertFalse(summary.callCounts.isEmpty)
    }

    /// 828 MB must not be re-read every refresh. `filesOpened` is the real
    /// signal here: `bytesRead == 0` alone would also pass a version that
    /// opens and re-reads every file but merely fails to count the bytes, so
    /// the second scan must additionally never have opened the file at all.
    func testResumesFromTheStoredOffset() async throws {
        let evidence = SessionEvidence()
        let first = await evidence.scan(projectsRoot: root, since: nil)
        let second = await evidence.scan(projectsRoot: root, since: nil)
        XCTAssertGreaterThan(first.bytesRead, 0)
        XCTAssertGreaterThan(first.filesOpened, 0)
        XCTAssertEqual(second.bytesRead, 0, "nothing new to read")
        XCTAssertEqual(second.filesOpened, 0, "second pass must not open the file at all")
    }

    /// A truncated or replaced transcript must be rescanned from zero rather
    /// than seeking past its new, shorter end.
    func testRescansFromZeroWhenFileShrinks() async throws {
        let session = root.appendingPathComponent("-Users-someone-demo")
        let file = session.appendingPathComponent("a.jsonl")
        let evidence = SessionEvidence()
        _ = await evidence.scan(projectsRoot: root, since: nil)

        let replacement =
            #"{"type":"assistant","timestamp":"2026-08-02T09:00:00.000Z","message":{"usage":{},"content":[{"type":"tool_use","name":"Bash"}]}}"#
        try replacement.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertLessThan(replacement.utf8.count, 300, "fixture must actually be shorter")

        let second = await evidence.scan(projectsRoot: root, since: nil)
        XCTAssertGreaterThan(second.bytesRead, 0, "shrunk file must be reopened, not skipped")
        XCTAssertEqual(second.callCounts["Bash"], 1)
    }

    /// Only new bytes are appended in practice, but growth after a shrink
    /// must still be read correctly rather than staying wedged.
    func testGrowsAfterShrinking() async throws {
        let session = root.appendingPathComponent("-Users-someone-demo")
        let file = session.appendingPathComponent("a.jsonl")
        let evidence = SessionEvidence()
        _ = await evidence.scan(projectsRoot: root, since: nil)

        try "".write(to: file, atomically: true, encoding: .utf8)
        _ = await evidence.scan(projectsRoot: root, since: nil)

        let line =
            #"{"type":"assistant","timestamp":"2026-08-02T09:00:00.000Z","message":{"usage":{},"content":[{"type":"tool_use","name":"Read"}]}}"#
            + "\n"
        try line.write(to: file, atomically: true, encoding: .utf8)
        let third = await evidence.scan(projectsRoot: root, since: nil)
        XCTAssertEqual(third.callCounts["Read"], 1)
    }

    func testMissingRootIsNotAnError() async {
        let absent = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")
        let summary = await SessionEvidence().scan(projectsRoot: absent, since: nil)
        XCTAssertNil(summary.measured)
        XCTAssertTrue(summary.callCounts.isEmpty)
    }

    func testSessionEvidenceEnabledDefaultsToFalseAndRoundTrips() {
        let suite = UserDefaults(suiteName: "quotabar.session-evidence.\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: suite)
        XCTAssertFalse(settings.sessionEvidenceEnabled)
        settings.sessionEvidenceEnabled = true
        XCTAssertTrue(settings.sessionEvidenceEnabled)
    }
}
