import Foundation
import XCTest
@testable import QuotaBar

final class ActivityEvidenceTailerTests: XCTestCase {
    private var temporaryRoot: URL!

    override func setUpWithError() throws {
        temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-activity-reader-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryRoot,
                                                withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temporaryRoot)
    }

    func testUnchangedFileIsNotReopenedAfterItsCompleteLinesAreConsumed() async throws {
        let file = try makeFile("{\"event\":\"first\"}\n")
        let reader = IncrementalActivityJSONLReader()

        let initial = await reader.read(file, maximumBytes: 1_024)
        let unchanged = await reader.read(file, maximumBytes: 1_024)

        XCTAssertTrue(initial.opened)
        XCTAssertEqual(strings(initial.lines), [#"{"event":"first"}"#])
        XCTAssertFalse(unchanged.opened)
        XCTAssertEqual(unchanged.lines, [])
        XCTAssertEqual(unchanged.bytesRead, 0)
    }

    func testAppendedCompleteLineIsReturnedExactlyOnce() async throws {
        let file = try makeFile("{\"event\":\"first\"}\n")
        let reader = IncrementalActivityJSONLReader()
        _ = await reader.read(file, maximumBytes: 1_024)
        try append("{\"event\":\"second\"}\n", to: file)

        let appended = await reader.read(file, maximumBytes: 1_024)
        let unchanged = await reader.read(file, maximumBytes: 1_024)

        XCTAssertEqual(strings(appended.lines), [#"{"event":"second"}"#])
        XCTAssertFalse(unchanged.opened)
        XCTAssertEqual(unchanged.lines, [])
    }

    func testPartialFinalLineIsRetainedOnlyUntilItsNewlineArrives() async throws {
        let file = try makeFile("{\"event\":\"complete\"}\n{\"body\":\"sentinel-secret\"")
        let reader = IncrementalActivityJSONLReader()

        let first = await reader.read(file, maximumBytes: 1_024)
        try append("}\n", to: file)
        let completed = await reader.read(file, maximumBytes: 1_024)

        XCTAssertEqual(strings(first.lines), [#"{"event":"complete"}"#])
        XCTAssertEqual(strings(completed.lines), [#"{"body":"sentinel-secret"}"#])
    }

    func testTruncatedFileRestartsAtZero() async throws {
        let file = try makeFile("{\"event\":\"first\"}\n{\"event\":\"second\"}\n")
        let reader = IncrementalActivityJSONLReader()
        _ = await reader.read(file, maximumBytes: 1_024)
        try "{\"event\":\"new\"}\n".write(to: file, atomically: true, encoding: .utf8)

        let result = await reader.read(file, maximumBytes: 1_024)

        XCTAssertEqual(strings(result.lines), [#"{"event":"new"}"#])
        XCTAssertTrue(result.generationChanged)
    }

    func testInPlaceTruncationWithTheSameFileIdentityRestartsAtZero() async throws {
        let file = try makeFile("{\"event\":\"first\"}\n{\"event\":\"second\"}\n")
        let reader = IncrementalActivityJSONLReader()
        _ = await reader.read(file, maximumBytes: 1_024)
        XCTAssertEqual(truncate(file.path, 0), 0)
        try append("{\"event\":\"new\"}\n", to: file)

        let result = await reader.read(file, maximumBytes: 1_024)

        XCTAssertEqual(strings(result.lines), [#"{"event":"new"}"#])
        XCTAssertTrue(result.generationChanged)
    }

    func testSymbolicLinkIsRejectedWithoutOpeningItsTarget() async throws {
        let target = try makeFile("{\"event\":\"target\"}\n")
        let link = temporaryRoot.appendingPathComponent("linked.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let reader = IncrementalActivityJSONLReader()

        let result = await reader.read(link, maximumBytes: 1_024)

        XCTAssertFalse(result.opened)
        XCTAssertEqual(result.lines, [])
        XCTAssertEqual(result.bytesRead, 0)
    }

    func testDirectoryIsRejectedWithoutOpeningIt() async throws {
        let directory = temporaryRoot.appendingPathComponent("directory.jsonl", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let reader = IncrementalActivityJSONLReader()

        let result = await reader.read(directory, maximumBytes: 1_024)

        XCTAssertFalse(result.opened)
        XCTAssertEqual(result.lines, [])
    }

    func testResetForgetsConsumedOffset() async throws {
        let file = try makeFile("{\"event\":\"first\"}\n")
        let reader = IncrementalActivityJSONLReader()
        _ = await reader.read(file, maximumBytes: 1_024)
        await reader.reset()

        let afterReset = await reader.read(file, maximumBytes: 1_024)

        XCTAssertEqual(strings(afterReset.lines), [#"{"event":"first"}"#])
    }

    func testUnreadBytesOverCeilingDoNotAdvanceTheCursor() async throws {
        let file = try makeFile("{\"event\":\"first\"}\n{\"event\":\"second\"}\n")
        let reader = IncrementalActivityJSONLReader()
        let ceiling = #"{"event":"first"}"#.utf8.count + 1

        let limited = await reader.read(file, maximumBytes: ceiling)
        let recovered = await reader.read(file, maximumBytes: 1_024)

        XCTAssertFalse(limited.opened)
        XCTAssertTrue(limited.exceededMaximumBytes)
        XCTAssertEqual(limited.lines, [])
        XCTAssertEqual(strings(recovered.lines), [#"{"event":"first"}"#, #"{"event":"second"}"#])
    }

    /// A real Claude transcript is routinely several times the per-refresh
    /// ceiling. Rejecting it forever makes the feature useless on any
    /// established install, and attributing quota to work done before the user
    /// opted in is out of scope anyway — so a *first-seen* file may be seeded
    /// at a bounded tail, starting at a record boundary.
    func testUntrackedOversizedFileCanBeSeededToABoundedTail() async throws {
        let lines = (0..<50).map { "{\"event\":\"line-\($0)\"}" }
        let file = try makeFile(lines.joined(separator: "\n") + "\n")
        let reader = IncrementalActivityJSONLReader()
        let ceiling = 120

        let rejected = await reader.read(file, maximumBytes: ceiling)
        let seeded = await reader.seedTailIfUntracked(file, maximumBytes: ceiling)
        let tail = await reader.read(file, maximumBytes: ceiling)

        XCTAssertTrue(rejected.exceededMaximumBytes)
        XCTAssertTrue(seeded)
        XCTAssertEqual(tail.outcome, .read)
        XCTAssertFalse(tail.lines.isEmpty)
        XCTAssertLessThanOrEqual(tail.bytesRead, ceiling)
        // Whole records only: a seeded cursor never starts mid-line.
        for line in strings(tail.lines) {
            XCTAssertTrue(line.hasPrefix("{\"event\":\"line-"), "got \(line)")
            XCTAssertTrue(line.hasSuffix("\"}"), "got \(line)")
        }
        XCTAssertEqual(strings(tail.lines).last, "{\"event\":\"line-49\"}",
                       "the tail must end at the newest complete record")
    }

    /// The other half of the contract, unchanged: once a file is tracked, a
    /// burst larger than the ceiling still fails closed rather than skipping
    /// records in the middle of a session.
    func testTrackedFileGrowingPastTheCeilingIsStillRefusedAndNotSeeded() async throws {
        let file = try makeFile("{\"event\":\"first\"}\n")
        let reader = IncrementalActivityJSONLReader()
        _ = await reader.read(file, maximumBytes: 1_024)
        try append(String(repeating: "{\"event\":\"x\"}\n", count: 400), to: file)

        let refused = await reader.read(file, maximumBytes: 64)
        let seeded = await reader.seedTailIfUntracked(file, maximumBytes: 64)

        XCTAssertTrue(refused.exceededMaximumBytes)
        XCTAssertFalse(seeded, "a tracked cursor must never skip forward silently")
    }

    func testSeedingASmallUntrackedFileKeepsEveryRecord() async throws {
        let file = try makeFile("{\"event\":\"only\"}\n")
        let reader = IncrementalActivityJSONLReader()

        let seeded = await reader.seedTailIfUntracked(file, maximumBytes: 1_024)
        let read = await reader.read(file, maximumBytes: 1_024)

        XCTAssertTrue(seeded)
        XCTAssertEqual(strings(read.lines), [#"{"event":"only"}"#],
                       "a file within the ceiling loses nothing to seeding")
    }

    func testSeedingRejectsSymbolicLinksAndMissingFiles() async throws {
        let target = try makeFile("{\"event\":\"target\"}\n")
        let link = temporaryRoot.appendingPathComponent("link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let reader = IncrementalActivityJSONLReader()

        let linked = await reader.seedTailIfUntracked(link, maximumBytes: 1_024)
        let missing = await reader.seedTailIfUntracked(
            temporaryRoot.appendingPathComponent("absent.jsonl"), maximumBytes: 1_024)

        XCTAssertFalse(linked)
        XCTAssertFalse(missing)
    }

    func testSamePathReplacementWithEqualSizeRestartsFromTheReplacement() async throws {
        let file = try makeFile("{\"event\":\"first\"}\n")
        let reader = IncrementalActivityJSONLReader()
        _ = await reader.read(file, maximumBytes: 1_024)
        try replace(file, with: "{\"event\":\"other\"}\n")

        let replacement = await reader.read(file, maximumBytes: 1_024)

        XCTAssertEqual(strings(replacement.lines), [#"{"event":"other"}"#])
        XCTAssertTrue(replacement.generationChanged)
    }

    func testSamePathReplacementWithLargerSizeRestartsFromTheReplacement() async throws {
        let file = try makeFile("{\"event\":\"first\"}\n")
        let reader = IncrementalActivityJSONLReader()
        _ = await reader.read(file, maximumBytes: 1_024)
        try replace(file, with: "{\"event\":\"replacement\"}\n")

        let replacement = await reader.read(file, maximumBytes: 1_024)

        XCTAssertEqual(strings(replacement.lines), [#"{"event":"replacement"}"#])
        XCTAssertTrue(replacement.generationChanged)
    }

    func testReplacementRecoversAfterAnOverCeilingRejection() async throws {
        let file = try makeFile("{\"event\":\"first\"}\n{\"event\":\"second\"}\n")
        let reader = IncrementalActivityJSONLReader()
        _ = await reader.read(file, maximumBytes: 1)
        try replace(file, with: "{\"event\":\"replacement\"}\n")

        let replacement = await reader.read(file, maximumBytes: 1_024)

        XCTAssertEqual(strings(replacement.lines), [#"{"event":"replacement"}"#])
    }

    func testUnreadableRegularFileReportsFailureWithoutContent() async throws {
        let file = try makeFile("{\"event\":\"secret\"}\n")
        XCTAssertEqual(chmod(file.path, 0), 0)
        defer { _ = chmod(file.path, S_IRUSR | S_IWUSR) }
        let reader = IncrementalActivityJSONLReader()

        let result = await reader.read(file, maximumBytes: 1_024)

        XCTAssertEqual(result.outcome, .failure)
        XCTAssertFalse(result.opened)
        XCTAssertEqual(result.bytesRead, 0)
        XCTAssertEqual(result.lines, [])
    }

    func testSeekFailureReportsFailureWithoutContent() async throws {
        let file = try makeFile("{\"event\":\"secret\"}\n")
        let reader = IncrementalActivityJSONLReader(failureInjection: .seek)

        let result = await reader.read(file, maximumBytes: 1_024)

        assertContentFreeFailure(result)
    }

    func testReadFailureReportsFailureWithoutContent() async throws {
        let file = try makeFile("{\"event\":\"secret\"}\n")
        let reader = IncrementalActivityJSONLReader(failureInjection: .read)

        let result = await reader.read(file, maximumBytes: 1_024)

        assertContentFreeFailure(result)
    }

    func testRetainingOnlyActiveFilesBoundsCursorsAndEvictedFileRestartsAtZero() async throws {
        let retained = try makeFile("{\"event\":\"retained\"}\n")
        let evicted = try makeFile("{\"event\":\"evicted\"}\n")
        let reader = IncrementalActivityJSONLReader()
        _ = await reader.read(retained, maximumBytes: 1_024)
        _ = await reader.read(evicted, maximumBytes: 1_024)

        let initialCount = await reader.retainedCursorCount()
        XCTAssertEqual(initialCount, 2)
        await reader.retainOnly([retained])
        let replayed = await reader.read(evicted, maximumBytes: 1_024)

        let reenteredCount = await reader.retainedCursorCount()
        XCTAssertEqual(reenteredCount, 2)
        XCTAssertEqual(strings(replayed.lines), [#"{"event":"evicted"}"#])
        XCTAssertFalse(replayed.generationChanged,
                       "an intentionally evicted cursor re-enters as a fresh generation")
    }

    private func makeFile(_ contents: String) throws -> URL {
        let file = temporaryRoot.appendingPathComponent("\(UUID().uuidString).jsonl")
        try contents.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private func append(_ contents: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        handle.write(contents.data(using: .utf8)!)
    }

    private func replace(_ file: URL, with contents: String) throws {
        let temporary = temporaryRoot.appendingPathComponent("replacement-\(UUID().uuidString)")
        try contents.write(to: temporary, atomically: true, encoding: .utf8)
        _ = try FileManager.default.replaceItemAt(file, withItemAt: temporary)
    }

    private func strings(_ lines: [Data]) -> [String] {
        lines.map { String(decoding: $0, as: UTF8.self) }
    }

    private func assertContentFreeFailure(_ result: IncrementalActivityJSONLReader.ReadResult,
                                          file: StaticString = #filePath,
                                          line: UInt = #line) {
        XCTAssertEqual(result.outcome, .failure, file: file, line: line)
        XCTAssertEqual(result.lines, [], file: file, line: line)
        XCTAssertEqual(result.bytesRead, 0, file: file, line: line)
        XCTAssertFalse(result.exceededMaximumBytes, file: file, line: line)
        XCTAssertFalse(result.generationChanged, file: file, line: line)
    }
}
