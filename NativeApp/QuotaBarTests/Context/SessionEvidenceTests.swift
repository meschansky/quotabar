import XCTest
@testable import QuotaBar

final class SessionEvidenceTests: XCTestCase {

    private var root: URL!
    private var session: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("quotabar-evidence-\(UUID().uuidString)")
        session = root.appendingPathComponent("-Users-someone-demo")
        try FileManager.default.createDirectory(
            at: session, withIntermediateDirectories: true)

        // Two assistant turns: the first carries the startup cost. The
        // second's usage numbers are deliberately different from the
        // first's (333 vs 70,752) so a mutant that deletes the
        // `measured == nil` guard and lets a later turn overwrite it is
        // actually caught — the two turns used to sum to the same total,
        // which made that mutation invisible.
        let lines = [
            #"{"type":"assistant","timestamp":"2026-08-01T09:00:00.000Z","message":{"usage":{"input_tokens":2,"cache_creation_input_tokens":41715,"cache_read_input_tokens":29037},"content":[{"type":"tool_use","name":"mcp__drawio__open"}]}}"#,
            #"{"type":"assistant","timestamp":"2026-08-01T09:05:00.000Z","message":{"usage":{"input_tokens":9,"cache_creation_input_tokens":111,"cache_read_input_tokens":222},"content":[{"type":"tool_use","name":"Bash"},{"type":"tool_use","name":"mcp__drawio__save"}]}}"#,
            "not json at all",
        ].joined(separator: "\n") + "\n"
        // Trailing newline matters: without it the last line is a chunk
        // with no terminator and, per the incremental reader, is left
        // unconsumed rather than parsed — it would never get a chance to be
        // counted as skipped.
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
        let file = session.appendingPathComponent("a.jsonl")
        let evidence = SessionEvidence()
        _ = await evidence.scan(projectsRoot: root, since: nil)

        let replacement =
            #"{"type":"assistant","timestamp":"2026-08-02T09:00:00.000Z","message":{"usage":{},"content":[{"type":"tool_use","name":"Bash"}]}}"#
            + "\n"
        try replacement.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertLessThan(replacement.utf8.count, 300, "fixture must actually be shorter")

        let second = await evidence.scan(projectsRoot: root, since: nil)
        XCTAssertGreaterThan(second.bytesRead, 0, "shrunk file must be reopened, not skipped")
        XCTAssertEqual(second.callCounts["Bash"], 1)
    }

    /// Only new bytes are appended in practice, but growth after a shrink
    /// must still be read correctly rather than staying wedged.
    func testGrowsAfterShrinking() async throws {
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

    /// A line still being written when a scan lands must not be lost: the
    /// offset must not advance past it, so a later pass — once the writer
    /// finishes the line — sees and counts the completed record instead of
    /// two unparseable fragments.
    func testPartialTrailingLineIsCompletedNotLost() async throws {
        let file = session.appendingPathComponent("partial.jsonl")
        let evidence = SessionEvidence()

        let half =
            #"{"type":"assistant","timestamp":"2026-08-03T09:00:00.000Z","message":{"usage":{},"content":[{"type":"tool_use","name":"Grep"#
        try half.write(to: file, atomically: true, encoding: .utf8)
        let first = await evidence.scan(projectsRoot: root, since: nil)
        XCTAssertNil(first.callCounts["Grep"], "a half-written line must not be parsed yet")

        let complete = half + #""}]}}"# + "\n"
        try complete.write(to: file, atomically: true, encoding: .utf8)
        let second = await evidence.scan(projectsRoot: root, since: nil)
        XCTAssertEqual(second.callCounts["Grep"], 1,
                       "the completed record must eventually be counted, not lost")
    }

    /// The privacy promise: only tool-use names, timestamps and usage totals
    /// are ever retained. This fixture carries realistic user message text,
    /// assistant prose, an absolute path, and populated tool `input`
    /// arguments — none of that may reach the returned Summary. The check is
    /// two layers: hand-enumerated fields (better failure messages when they
    /// fire) plus `String(describing: summary)`, which reflects over the
    /// struct as it exists at test time — so a field added to `Summary`
    /// later is covered automatically, not just the fields known when this
    /// test was written. A positive assertion on `callCounts["Bash"]` proves
    /// the fixture actually got parsed, so a typo that made it parse nothing
    /// couldn't pass this test vacuously.
    func testNoMessageTextOrToolInputLeaksIntoTheSummary() async throws {
        let secretProse = "Sure, I will rename that file and delete the old backup for you."
        let secretUserText = "My API key is sk-ABC123XYZ and I live at 42 Wallaby Way, Sydney."
        let secretPath = "/Users/alice/Documents/tax-return-2025.pdf"
        let secretInput = "correct-horse-battery-staple-42"

        let userLine = """
        {"type":"user","timestamp":"2026-08-03T08:59:00.000Z","message":{"content":[{"type":"text","text":"\(secretUserText)"}]}}
        """
        let assistantLine = """
        {"type":"assistant","timestamp":"2026-08-03T09:00:00.000Z","message":{"usage":{"cache_creation_input_tokens":10,"cache_read_input_tokens":20},"content":[{"type":"text","text":"\(secretProse)"},{"type":"tool_use","name":"Bash","input":{"command":"cat \(secretPath)","password":"\(secretInput)"}}]}}
        """
        // Deliberately only one tool_use block carries "input": a second,
        // secret-free block placed after it would overwrite a hypothetical
        // "last value wins" leak field before the summary is even returned,
        // hiding exactly the regression this test exists to catch.
        try (userLine + "\n" + assistantLine + "\n").write(
            to: session.appendingPathComponent("secret.jsonl"),
            atomically: true, encoding: .utf8)

        let summary = await SessionEvidence().scan(projectsRoot: root, since: nil)

        // The fixture must actually have been parsed — otherwise every
        // "doesn't contain the secret" assertion below passes vacuously.
        // (1 from the shared setUp fixture's a.jsonl + 1 from this test's
        // own secret.jsonl.)
        XCTAssertEqual(summary.callCounts["Bash"], 2)

        // Hand-enumerated fields, for a readable failure message...
        var retained: [String] = []
        for (key, _) in summary.callCounts { retained.append(key) }
        for (key, date) in summary.lastUsed {
            retained.append(key)
            retained.append("\(date)")
        }
        if let measured = summary.measured { retained.append("\(measured)") }
        // ...plus a reflective dump of the whole struct, so a new field
        // that starts retaining text is caught even before this test is
        // updated to enumerate it by hand.
        retained.append(String(describing: summary))
        let haystack = retained.joined(separator: "\n")

        XCTAssertFalse(haystack.contains(secretProse), "assistant prose leaked into the summary")
        XCTAssertFalse(haystack.contains(secretUserText), "user message text leaked into the summary")
        XCTAssertFalse(haystack.contains(secretPath), "an absolute path leaked into the summary")
        XCTAssertFalse(haystack.contains(secretInput), "tool input leaked into the summary")
    }

    /// Bounded so a corrupt or hostile transcript inventing endless distinct
    /// tool names can't grow retained memory without limit. 501 distinct
    /// names are offered; kept in sync with `SessionEvidence`'s private
    /// `maxDistinctKeys = 500`.
    func testCapsTheNumberOfDistinctKeysRetained() async throws {
        var lines: [String] = []
        for i in 0..<501 {
            lines.append(#"{"type":"assistant","timestamp":"2026-08-03T09:00:00.000Z","message":{"usage":{},"content":[{"type":"tool_use","name":"Tool\#(i)"}]}}"#)
        }
        try (lines.joined(separator: "\n") + "\n").write(
            to: session.appendingPathComponent("many-tools.jsonl"),
            atomically: true, encoding: .utf8)

        let summary = await SessionEvidence().scan(projectsRoot: root, since: nil)
        XCTAssertLessThanOrEqual(summary.callCounts.count, 500)
    }

    func testAttributionBoundsExtremelyLongToolNames() {
        let huge = String(repeating: "x", count: 5_000)
        let key = SessionEvidence.attribution(for: huge)
        XCTAssertLessThanOrEqual(key.count, 200)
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
