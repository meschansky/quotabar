import XCTest
@testable import QuotaBar

final class TranscriptTailReaderTests: XCTestCase {

    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-tail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testAbsentFileReturnsEmpty() {
        let url = tempRoot.appendingPathComponent("missing.jsonl")
        XCTAssertEqual(TranscriptTailReader.completeLines(at: url, maximumBytes: 1_024), [])
    }

    func testDirectoryIsSkipped() throws {
        let dir = tempRoot.appendingPathComponent("not-a-file", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertEqual(TranscriptTailReader.completeLines(at: dir, maximumBytes: 1_024), [])
    }

    func testSymlinkIsSkipped() throws {
        let target = try fixtureFile("{\"type\":\"user\"}\n")
        let link = tempRoot.appendingPathComponent("link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertEqual(TranscriptTailReader.completeLines(at: link, maximumBytes: 1_024), [])
    }

    func testFileSmallerThanLimitReturnsAllCompleteLines() throws {
        let url = try fixtureFile("{\"a\":1}\n{\"b\":2}\n")
        let lines = TranscriptTailReader.completeLines(at: url, maximumBytes: 1_024)
        XCTAssertEqual(lines, [#"{"a":1}"#, #"{"b":2}"#])
    }

    func testFileLargerThanLimitReadsOnlyTheTail() throws {
        let prefix = String(repeating: "a", count: 100)
        let body = prefix + "\n{\"kept\":true}\n"
        let url = try fixtureFile(body)
        let lines = TranscriptTailReader.completeLines(at: url, maximumBytes: 32)
        XCTAssertEqual(lines, [#"{"kept":true}"#])
        XCTAssertFalse(lines.contains(where: { $0.contains(prefix) }))
    }

    func testAClippedLeadingJSONLineIsDiscarded() throws {
        let url = try fixtureFile(String(repeating: "x", count: 64)
            + "\n{\"type\":\"user\"}\n")
        let lines = TranscriptTailReader.completeLines(at: url, maximumBytes: 32)
        XCTAssertEqual(lines, [#"{"type":"user"}"#])
    }

    func testTrailingCompleteRecordIsKept() throws {
        let url = try fixtureFile("{\"first\":1}\n{\"second\":2}\n")
        let lines = TranscriptTailReader.completeLines(at: url, maximumBytes: 1_024)
        XCTAssertEqual(lines.last, #"{"second":2}"#)
    }

    func testIncompleteFinalRecordIsDiscarded() throws {
        let url = try fixtureFile("{\"ok\":true}\n{\"partial\":")
        let lines = TranscriptTailReader.completeLines(at: url, maximumBytes: 1_024)
        XCTAssertEqual(lines, [#"{"ok":true}"#])
    }

    func testInvalidUTF8IsReplacedRatherThanThrowing() throws {
        let url = tempRoot.appendingPathComponent("binary.jsonl")
        var data = Data()
        data.append(contentsOf: [0xFF, 0xFE]) // invalid UTF-8
        data.append(contentsOf: "\n{\"type\":\"user\"}\n".utf8)
        try data.write(to: url)
        let lines = TranscriptTailReader.completeLines(at: url, maximumBytes: 1_024)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[1], #"{"type":"user"}"#)
        // Replacement characters may appear in the first "line" but must not crash.
        XCTAssertFalse(lines[1].isEmpty)
    }

    func testByteCeilingIsEnforced() throws {
        // 200 complete one-byte lines plus newlines; ceiling of 50 should
        // retain far fewer than 200 lines and never more than the ceiling
        // of bytes from the file end.
        let body = String(repeating: "x\n", count: 200)
        let url = try fixtureFile(body)
        let lines = TranscriptTailReader.completeLines(at: url, maximumBytes: 50)
        XCTAssertLessThan(lines.count, 200)
        let joined = lines.joined(separator: "\n")
        XCTAssertLessThanOrEqual(joined.utf8.count, 50)
    }

    // MARK: - Helpers

    private func fixtureFile(_ contents: String) throws -> URL {
        let url = tempRoot.appendingPathComponent("\(UUID().uuidString).jsonl")
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
