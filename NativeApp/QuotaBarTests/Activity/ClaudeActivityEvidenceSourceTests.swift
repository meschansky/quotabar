import Foundation
import XCTest
@testable import QuotaBar

final class ClaudeActivityEvidenceSourceTests: XCTestCase {
    private let since = ISO8601.date(from: "2026-08-05T00:00:00Z")!
    private let source = ClaudeActivityEvidenceSource()
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-claude-activity-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    func testSanitizedFixtureClassifiesRealTurnsAndRetainsOnlySafeEvidence() async throws {
        try installSanitizedFixture()

        let source = ClaudeActivityEvidenceSource()
        let batch = await source.scan(home: home, since: since)
        let state = await source.safeState()

        XCTAssertTrue(batch.succeeded)
        XCTAssertEqual(batch.filesOpened, 1)
        XCTAssertEqual(batch.segments, [
            segment(start: "2026-08-05T10:00:00Z", end: "2026-08-05T10:01:00Z",
                    category: .buildEdit, confidence: .medium, weight: 100),
            segment(start: "2026-08-05T10:05:00Z", end: "2026-08-05T10:06:00Z",
                    category: .reviewExplain, confidence: .medium, weight: 5),
        ])
        XCTAssertGreaterThanOrEqual(batch.linesSkipped, 3,
                                    "malformed and unsupported records must be accounted for")

        let retained = String(describing: batch)
        for forbidden in [
            "SENTINEL_USER_PROMPT", "SENTINEL_ASSISTANT_RESPONSE",
            "SENTINEL_TOOL_ARGUMENT", "SENTINEL_TOOL_RESULT",
            "SENTINEL_INJECTED_COMMAND_OUTPUT",
            "SENTINEL_COMMAND", "/Users/fixture/private-project",
            "Implement the activity adapter", "Review the privacy boundary",
        ] {
            XCTAssertFalse(retained.contains(forbidden), "unsafe value leaked: \(forbidden)")
        }
        XCTAssertEqual(state.pendingSegmentCount, 1)
        XCTAssertEqual(state.retainedCursorCount, 1)
    }

    func testIncrementalScansUpdateOnlySafePendingEvidenceAndResetReplaysIt() async throws {
        let file = try writeSession(
            relative: ".claude/projects/-fixture/incremental.jsonl",
            lines: [
                user("2026-08-05T11:00:00Z", content: #""Implement the parser""#),
                assistant("2026-08-05T11:01:00Z", usage: #""input_tokens":2,"output_tokens":3"#,
                          blocks: #"[{"type":"tool_use","name":"Edit","input":{"secret":"FIRST_SENTINEL"}}]"#),
            ])
        let source = ClaudeActivityEvidenceSource()

        let first = await source.scan(home: home, since: since)
        try append([
            assistant("2026-08-05T11:02:00Z", usage: #""cache_read_input_tokens":7"#,
                      blocks: #"[{"type":"text","text":"SECOND_SENTINEL"}]"#),
        ], to: file)
        let updated = await source.scan(home: home, since: since)
        try append([
            user("2026-08-05T11:03:00Z", content: #""Explain what changed""#),
        ], to: file)
        let nextTurn = await source.scan(home: home, since: since)
        let unchanged = await source.scan(home: home, since: since)
        await source.reset()
        let replayed = await source.scan(home: home, since: since)

        XCTAssertEqual(first.segments, [
            segment(start: "2026-08-05T11:00:00Z", end: "2026-08-05T11:01:00Z",
                    category: .buildEdit, confidence: .medium, weight: 5),
        ])
        XCTAssertEqual(updated.segments, [
            segment(start: "2026-08-05T11:00:00Z", end: "2026-08-05T11:02:00Z",
                    category: .buildEdit, confidence: .medium, weight: 12),
        ])
        XCTAssertEqual(nextTurn.segments, [
            segment(start: "2026-08-05T11:00:00Z", end: "2026-08-05T11:02:00Z",
                    category: .buildEdit, confidence: .medium, weight: 12),
            segment(start: "2026-08-05T11:03:00Z", end: "2026-08-05T11:03:00Z",
                    category: .reviewExplain, confidence: .medium, weight: nil),
        ])
        XCTAssertTrue(unchanged.segments.isEmpty)
        XCTAssertEqual(unchanged.filesOpened, 0)
        XCTAssertEqual(replayed.segments.count, 2)
        XCTAssertFalse(String(describing: updated).contains("SECOND_SENTINEL"))
    }

    func testToolNameLimitIsAppliedBeforeClassification() async throws {
        let ignoredWrite = Array(repeating: #"{"type":"tool_use","name":"Read"}"#,
                                 count: ActivityAttributionLimits.maximumToolNamesPerSegment)
            + [#"{"type":"tool_use","name":"Edit"}"#]
        _ = try writeSession(
            relative: ".claude/projects/-fixture/tool-limit.jsonl",
            lines: [
                user("2026-08-05T12:00:00Z", content: #""Implement and research options""#),
                assistant("2026-08-05T12:01:00Z", usage: "", blocks: "[\(ignoredWrite.joined(separator: ","))]"),
            ])

        let batch = await ClaudeActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.segments.map(\.category), [.unclassified],
                       "the 201st tool name must not influence classification")
    }

    func testUserTextIsBoundedBeforeClassification() async throws {
        let prompt = String(repeating: "x", count:
            ActivityAttributionLimits.maximumUserTextCharacters) + " implement"
        _ = try writeSession(relative: ".claude/projects/-fixture/text-limit.jsonl",
                             lines: [user("2026-08-05T12:10:00Z", content: quoted(prompt))])

        let batch = await ClaudeActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.segments.map(\.category), [.unclassified],
                       "intent beyond the text ceiling must not be inspected")
    }

    func testIndividualToolNamesAreBoundedBeforeClassification() {
        let value = String(repeating: "x", count: 200) + "SENTINEL_TOOL_SUFFIX"

        let bounded = ClaudeActivityEvidenceSource.boundedToolName(value)

        XCTAssertEqual(bounded?.count, 200)
        XCTAssertFalse(bounded?.contains("SENTINEL_TOOL_SUFFIX") == true)
        XCTAssertEqual(ClaudeActivityEvidenceSource.boundedToolName("Edit"), "Edit")
    }

    func testMalformedControlFlagTypesFailClosed() async throws {
        _ = try writeSession(relative: ".claude/projects/-fixture/control-flags.jsonl",
                             lines: [
                                #"{"type":"user","timestamp":"2026-08-05T12:20:00Z","isMeta":"false","message":{"content":"Implement leaked meta"}}"#,
                                #"{"type":"user","timestamp":"2026-08-05T12:21:00Z","isSidechain":0,"message":{"content":"Debug leaked sidechain"}}"#,
                                user("2026-08-05T12:22:00Z", content: #""Review the safe record""#),
                             ])

        let batch = await ClaudeActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.segments.map(\.category), [.reviewExplain])
        XCTAssertGreaterThanOrEqual(batch.linesSkipped, 2)
    }

    func testUsageOverflowPermanentlyPoisonsSegmentWeight() async throws {
        _ = try writeSession(relative: ".claude/projects/-fixture/overflow.jsonl",
                             lines: [
                                user("2026-08-05T12:30:00Z", content: #""Implement overflow handling""#),
                                assistant("2026-08-05T12:31:00Z", usage: #""input_tokens":1e308"#,
                                          blocks: "[]"),
                                assistant("2026-08-05T12:32:00Z", usage: #""output_tokens":1e308"#,
                                          blocks: "[]"),
                                assistant("2026-08-05T12:33:00Z", usage: #""input_tokens":7"#,
                                          blocks: "[]"),
                             ])

        let batch = await ClaudeActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.segments.count, 1)
        XCTAssertNil(batch.segments.first?.usageWeight,
                     "later valid usage must not resurrect a poisoned partial total")
    }

    func testCandidateFilesAreBoundedAndEqualDatesUsePathTieBreak() async throws {
        let commonDate = ISO8601.date(from: "2026-08-05T14:00:00Z")!
        for index in 0...ActivityAttributionLimits.candidateFilesPerSource {
            let categoryText = index == ActivityAttributionLimits.candidateFilesPerSource
                ? "Debug the failing test"
                : "Implement item \(index)"
            _ = try writeSession(
                relative: String(format: ".claude/projects/-fixture/%02d.jsonl", index),
                lines: [user(String(format: "2026-08-05T13:%02d:00Z", index),
                             content: quoted(categoryText))],
                modifiedAt: commonDate.addingTimeInterval(TimeInterval(index)))
        }

        let batch = await ClaudeActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.segments.count, ActivityAttributionLimits.candidateFilesPerSource)
        XCTAssertEqual(batch.segments.first?.category, .debugTest,
                       "newest candidates must be inspected first")
        XCTAssertFalse(batch.segments.contains { $0.startedAt == ISO8601.date(from: "2026-08-05T13:00:00Z") })

        let tieHome = home.appendingPathComponent("tie-home", isDirectory: true)
        try FileManager.default.createDirectory(at: tieHome, withIntermediateDirectories: true)
        _ = try writeSession(relative: ".claude/projects/-fixture/b.jsonl",
                             lines: [user("2026-08-05T15:00:00Z", content: #""Debug the crash""#)],
                             modifiedAt: commonDate, under: tieHome)
        _ = try writeSession(relative: ".claude/projects/-fixture/a.jsonl",
                             lines: [user("2026-08-05T15:00:00Z", content: #""Implement the feature""#)],
                             modifiedAt: commonDate, under: tieHome)

        let tied = await ClaudeActivityEvidenceSource().scan(home: tieHome, since: since)
        XCTAssertEqual(tied.segments.map(\.category), [.buildEdit, .debugTest])
    }

    func testSegmentsPerFileAreCapped() async throws {
        let lines = (0...ActivityAttributionLimits.maximumSegmentsPerFile).map { index in
            user("2026-08-05T16:00:00Z", content: quoted("Implement item \(index)"))
        }
        _ = try writeSession(relative: ".claude/projects/-fixture/many.jsonl", lines: lines)

        let batch = await ClaudeActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.segments.count, ActivityAttributionLimits.maximumSegmentsPerFile)
        XCTAssertGreaterThan(batch.linesSkipped, 0)
    }

    func testPendingStateIsClearedWhenFileIdentityIsReplaced() async throws {
        let file = try writeSession(relative: ".claude/projects/-fixture/replaced.jsonl",
                                    lines: [
                                        user("2026-08-05T16:10:00Z",
                                             content: #""Implement the old feature""#),
                                        assistant("2026-08-05T16:11:00Z", usage: #""input_tokens":3"#,
                                                  blocks: "[]"),
                                    ])
        let source = ClaudeActivityEvidenceSource()
        _ = await source.scan(home: home, since: since)
        try replace(file, with: [
            user("2026-08-05T16:20:00Z", content: #""Debug the replacement crash""#),
        ])

        let replacement = await source.scan(home: home, since: since)

        XCTAssertEqual(replacement.segments.map(\.category), [.debugTest])
        XCTAssertEqual(replacement.segments.map(\.startedAt),
                       [ISO8601.date(from: "2026-08-05T16:20:00Z")!])
    }

    func testPendingStateIsClearedAfterSameIdentityTruncation() async throws {
        let file = try writeSession(relative: ".claude/projects/-fixture/truncated.jsonl",
                                    lines: [
                                        user("2026-08-05T16:30:00Z",
                                             content: quoted("Implement " + String(repeating: "old", count: 200))),
                                    ])
        let source = ClaudeActivityEvidenceSource()
        _ = await source.scan(home: home, since: since)
        XCTAssertEqual(truncate(file.path, 0), 0)
        try append([user("2026-08-05T16:40:00Z", content: #""Review the replacement""#)],
                   to: file)

        let replacement = await source.scan(home: home, since: since)

        XCTAssertEqual(replacement.segments.map(\.category), [.reviewExplain])
        XCTAssertEqual(replacement.segments.map(\.startedAt),
                       [ISO8601.date(from: "2026-08-05T16:40:00Z")!])
    }

    func testCandidateEvictionDropsPendingAndCursorTogetherThenReentryReplaysSafely() async throws {
        let base = ISO8601.date(from: "2026-08-05T16:50:00Z")!
        let target = try writeSession(relative: ".claude/projects/-fixture/target.jsonl",
                                      lines: [user("2026-08-05T16:50:00Z",
                                                   content: #""Implement the target""#)],
                                      modifiedAt: base)
        for index in 1..<ActivityAttributionLimits.candidateFilesPerSource {
            _ = try writeSession(
                relative: String(format: ".claude/projects/-fixture/filler-%02d.jsonl", index),
                lines: [user("2026-08-05T16:51:00Z", content: quoted("Review filler \(index)"))],
                modifiedAt: base.addingTimeInterval(TimeInterval(index)))
        }
        let source = ClaudeActivityEvidenceSource()
        _ = await source.scan(home: home, since: since)
        let initialState = await source.safeState()
        XCTAssertEqual(initialState.retainedCursorCount,
                       ActivityAttributionLimits.candidateFilesPerSource)

        _ = try writeSession(relative: ".claude/projects/-fixture/newest.jsonl",
                             lines: [user("2026-08-05T16:52:00Z", content: #""Review newest""#)],
                             modifiedAt: base.addingTimeInterval(100))
        _ = await source.scan(home: home, since: since)
        let evictedState = await source.safeState()
        XCTAssertEqual(evictedState.retainedCursorCount,
                       ActivityAttributionLimits.candidateFilesPerSource)

        try append([
            assistant("2026-08-05T16:53:00Z", usage: #""input_tokens":9"#, blocks: "[]"),
        ], to: target)
        try FileManager.default.setAttributes([.modificationDate: base.addingTimeInterval(200)],
                                              ofItemAtPath: target.path)
        let reentered = await source.scan(home: home, since: since)
        let state = await source.safeState()

        XCTAssertTrue(reentered.segments.contains {
            $0.startedAt == ISO8601.date(from: "2026-08-05T16:50:00Z")
                && $0.category == .buildEdit && $0.usageWeight == 9
        })
        XCTAssertLessThanOrEqual(state.pendingSegmentCount,
                                 ActivityAttributionLimits.candidateFilesPerSource)
        XCTAssertLessThanOrEqual(state.retainedCursorCount,
                                 ActivityAttributionLimits.candidateFilesPerSource)
    }

    /// A real transcript is bigger than one refresh may read. Seen for the
    /// first time it is seeded at a record boundary near its end and scanned
    /// from there — the backlog is skipped, which is also the only honest
    /// answer, since usage before the opt-in is not attributable.
    func testFirstSeenOversizedTranscriptIsSeededToItsTailAndSucceeds() async throws {
        // ~2 KB per record, so the file passes the ceiling in a few thousand
        // lines and its 2 MB tail stays under the per-file segment cap.
        let padded = quoted("Review the old backlog "
                            + String(repeating: "x", count: 2_000))
        let filler = Array(repeating: user("2026-08-05T16:00:00Z", content: padded),
                           count: 3_000)
        let file = try writeSession(
            relative: ".claude/projects/-fixture/oversized.jsonl",
            lines: filler + [user("2026-08-05T17:00:00Z",
                                  content: #""Implement recovery""#)])
        let size = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
        XCTAssertGreaterThan(size, ActivityAttributionLimits.transcriptTailBytes,
                             "sanity: the fixture must exceed one refresh ceiling")

        let batch = await ClaudeActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertTrue(batch.succeeded)
        XCTAssertLessThanOrEqual(batch.bytesRead,
                                 ActivityAttributionLimits.transcriptTailBytes)
        XCTAssertEqual(batch.segments.last?.category, .buildEdit,
                       "the newest turn must be classified")
        XCTAssertLessThan(batch.segments.count, filler.count,
                          "the pre-opt-in backlog is skipped, not attributed")
    }

    /// The other half of the ceiling contract: once a file is tracked, a burst
    /// larger than one refresh still fails closed rather than skipping records
    /// in the middle of a live session.
    func testTrackedTranscriptGrowingPastTheCeilingStillFailsClosed() async throws {
        let file = try writeSession(
            relative: ".claude/projects/-fixture/burst.jsonl",
            lines: [user("2026-08-05T17:10:00Z", content: #""Implement the start""#)])
        let source = ClaudeActivityEvidenceSource()
        let first = await source.scan(home: home, since: since)
        let padded = quoted("Debug the burst " + String(repeating: "x", count: 2_000))
        try append(Array(repeating: user("2026-08-05T17:11:00Z", content: padded),
                         count: 1_500),
                   to: file)

        let burst = await source.scan(home: home, since: since)

        XCTAssertTrue(first.succeeded)
        XCTAssertFalse(burst.succeeded)
        XCTAssertTrue(burst.segments.isEmpty)
        XCTAssertEqual(burst.bytesRead, 0)
    }

    func testReaderFailureMarksBatchUnsuccessfulWithoutEvidence() async throws {
        _ = try writeSession(relative: ".claude/projects/-fixture/failure.jsonl",
                             lines: [user("2026-08-05T18:00:00Z", content: #""Implement this""#)])
        let source = ClaudeActivityEvidenceSource(
            reader: IncrementalActivityJSONLReader(failureInjection: .read))

        let batch = await source.scan(home: home, since: since)

        XCTAssertFalse(batch.succeeded)
        XCTAssertTrue(batch.segments.isEmpty)
        XCTAssertEqual(batch.filesOpened, 1)
        XCTAssertEqual(batch.bytesRead, 0)
    }

    func testOldFilesAndSymlinksAreRejected() async throws {
        let oldDate = since.addingTimeInterval(-1)
        _ = try writeSession(relative: ".claude/projects/-fixture/old.jsonl",
                             lines: [user("2026-08-05T19:00:00Z", content: #""Implement old""#)],
                             modifiedAt: oldDate)
        let target = try writeSession(relative: "outside/target.jsonl",
                                      lines: [user("2026-08-05T19:01:00Z", content: #""Debug target""#)])
        let link = home.appendingPathComponent(".claude/projects/-fixture/link.jsonl")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let batch = await ClaudeActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertTrue(batch.succeeded)
        XCTAssertTrue(batch.segments.isEmpty)
        XCTAssertEqual(batch.filesOpened, 0)
    }

    // MARK: - Transient session evidence

    /// The whole point of this evidence: a name a person recognises, with the
    /// path it came from already gone by the time the batch exists.
    func testSessionEvidenceKeepsOnlyABoundedProjectDisplayName() async throws {
        let long = String(repeating: "a", count: 100)
        _ = try writeSession(
            relative: ".claude/projects/-fixture/named.jsonl",
            lines: [user("2026-08-05T10:00:00Z", content: #""Implement the parser""#,
                         cwd: "/Users/private/work/\(long)")])

        let batch = await ClaudeActivityEvidenceSource().scan(home: home, since: since)

        let session = try XCTUnwrap(batch.sessions.first)
        XCTAssertEqual(session.projectName.count,
                       ActivitySessionEvidence.maximumProjectNameCharacters)
        XCTAssertEqual(session.projectName, String(long.prefix(80)))
        XCTAssertEqual(session.provider, .claude)
        XCTAssertEqual(session.category, .buildEdit)
        XCTAssertEqual(session.lastActivityAt,
                       ISO8601.date(from: "2026-08-05T10:00:00Z")!)
        let rendered = String(describing: batch)
        XCTAssertFalse(rendered.contains("/Users/private"))
        XCTAssertFalse(rendered.contains("/Users"))
        XCTAssertFalse(rendered.contains("Implement the parser"))
    }

    func testResetIssuesNewLaunchScopedSessionKeys() async throws {
        _ = try writeSession(
            relative: ".claude/projects/-fixture/keys.jsonl",
            lines: [user("2026-08-05T10:10:00Z", content: #""Implement it""#,
                         cwd: "/tmp/fixture-project")])
        let source = ClaudeActivityEvidenceSource()

        let firstBatch = await source.scan(home: home, since: since)
        let first = try XCTUnwrap(firstBatch.sessions.first)
        await source.reset()
        let secondBatch = await source.scan(home: home, since: since)
        let second = try XCTUnwrap(secondBatch.sessions.first)

        XCTAssertEqual(first.projectName, "fixture-project")
        XCTAssertEqual(second.projectName, "fixture-project")
        XCTAssertNotEqual(first.sessionKey, second.sessionKey,
                          "a key must not survive a reset")
    }

    /// A session key is stable only while the file stays in the candidate set.
    func testSessionKeyIsStableAcrossIncrementalScansOfTheSameFile() async throws {
        let file = try writeSession(
            relative: ".claude/projects/-fixture/stable.jsonl",
            lines: [user("2026-08-05T10:20:00Z", content: #""Implement it""#,
                         cwd: "/tmp/stable-project")])
        let source = ClaudeActivityEvidenceSource()

        let firstBatch = await source.scan(home: home, since: since)
        let first = try XCTUnwrap(firstBatch.sessions.first)
        try append([user("2026-08-05T10:21:00Z", content: #""Review it""#,
                         cwd: "/tmp/stable-project")], to: file)
        let secondBatch = await source.scan(home: home, since: since)
        let second = try XCTUnwrap(secondBatch.sessions.first)

        XCTAssertEqual(first.sessionKey, second.sessionKey)
        XCTAssertEqual(second.category, .reviewExplain,
                       "the newest real user turn decides the category")
        XCTAssertEqual(second.lastActivityAt,
                       ISO8601.date(from: "2026-08-05T10:21:00Z")!)
    }

    /// An unchanged file returns no new records, and the session it already
    /// disclosed must stay visible rather than disappearing every other scan.
    func testAnUnchangedFileKeepsReportingItsSession() async throws {
        _ = try writeSession(
            relative: ".claude/projects/-fixture/idle.jsonl",
            lines: [user("2026-08-05T10:30:00Z", content: #""Implement it""#,
                         cwd: "/tmp/idle-project")])
        let source = ClaudeActivityEvidenceSource()

        _ = await source.scan(home: home, since: since)
        let unchanged = await source.scan(home: home, since: since)

        XCTAssertEqual(unchanged.filesOpened, 0)
        XCTAssertEqual(unchanged.sessions.map(\.projectName), ["idle-project"])
    }

    func testRecordsWithoutAUsableWorkingDirectoryEmitNoSession() async throws {
        _ = try writeSession(
            relative: ".claude/projects/-fixture/missing.jsonl",
            lines: [user("2026-08-05T10:40:00Z", content: #""Implement missing""#)])
        _ = try writeSession(
            relative: ".claude/projects/-fixture/nonstring.jsonl",
            lines: [#"{"type":"user","timestamp":"2026-08-05T10:41:00Z","cwd":42,"message":{"content":"Implement nonstring"}}"#])
        _ = try writeSession(
            relative: ".claude/projects/-fixture/root.jsonl",
            lines: [user("2026-08-05T10:42:00Z", content: #""Implement root""#,
                         cwd: "/")])
        _ = try writeSession(
            relative: ".claude/projects/-fixture/huge.jsonl",
            lines: [user("2026-08-05T10:43:00Z", content: #""Implement huge""#,
                         cwd: "/" + String(repeating: "b", count: 5_000))])

        let batch = await ClaudeActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertTrue(batch.sessions.isEmpty,
                      "a missing, non-string, empty or oversized cwd is not evidence")
        XCTAssertEqual(batch.segments.count, 4,
                       "but the turns themselves are still classified")
    }

    func testControlCharactersAreStrippedFromTheDisplayName() async throws {
        _ = try writeSession(
            relative: ".claude/projects/-fixture/control.jsonl",
            lines: [user("2026-08-05T10:50:00Z", content: #""Implement control""#,
                         cwd: "/tmp/we\u{202E}ird\u{0007}name")])

        let batch = await ClaudeActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.sessions.first?.projectName, "weirdname")
    }

    func testSessionsAreNewestFirstAndCappedWithCursorsAndKeysEvictedTogether()
        async throws {
        let base = ISO8601.date(from: "2026-08-05T11:00:00Z")!
        let count = ActivitySessionEvidence.maximumSessionsPerSource + 5
        for index in 0..<count {
            _ = try writeSession(
                relative: String(format: ".claude/projects/-fixture/many-%02d.jsonl", index),
                lines: [user(String(format: "2026-08-05T11:%02d:00Z", index),
                             content: #""Implement many""#,
                             cwd: String(format: "/tmp/project-%02d", index))],
                modifiedAt: base.addingTimeInterval(TimeInterval(index)))
        }
        let source = ClaudeActivityEvidenceSource()

        let batch = await source.scan(home: home, since: since)
        let state = await source.safeState()

        XCTAssertEqual(batch.sessions.count,
                       ActivitySessionEvidence.maximumSessionsPerSource)
        XCTAssertEqual(batch.sessions.map(\.lastActivityAt),
                       batch.sessions.map(\.lastActivityAt)
                           .sorted(by: >), "newest activity first")
        XCTAssertLessThanOrEqual(state.sessionCount,
                                 ActivityAttributionLimits.candidateFilesPerSource)
        XCTAssertEqual(state.sessionCount, state.retainedCursorCount,
                       "sessions are evicted with the same candidate set as cursors")
    }

    /// A rotated file is a different session even though its path did not
    /// change, so it must not inherit the old session's key or project name.
    func testFileRotationStartsANewSession() async throws {
        let file = try writeSession(
            relative: ".claude/projects/-fixture/rotated.jsonl",
            lines: [user("2026-08-05T10:55:00Z", content: #""Implement the old""#,
                         cwd: "/tmp/old-project")])
        let source = ClaudeActivityEvidenceSource()

        let firstBatch = await source.scan(home: home, since: since)
        let first = try XCTUnwrap(firstBatch.sessions.first)
        try replace(file, with: [user("2026-08-05T10:56:00Z",
                                      content: #""Debug the new""#,
                                      cwd: "/tmp/new-project")])
        let secondBatch = await source.scan(home: home, since: since)
        let second = try XCTUnwrap(secondBatch.sessions.first)

        XCTAssertEqual(first.projectName, "old-project")
        XCTAssertEqual(second.projectName, "new-project")
        XCTAssertNotEqual(first.sessionKey, second.sessionKey)
        XCTAssertEqual(secondBatch.sessions.count, 1,
                       "the replaced generation leaves nothing behind")
    }

    /// The reflection proof: nothing a transcript said may survive in the batch.
    func testNoRawTranscriptValueSurvivesInAnEmittedBatch() async throws {
        _ = try writeSession(
            relative: ".claude/projects/-fixture/sentinels.jsonl",
            lines: [
                user("2026-08-05T12:00:00Z",
                     content: quoted("Implement SENTINEL_PROMPT"),
                     cwd: "/Users/SENTINEL_USER/work/SENTINEL_PARENT/safe-name"),
                assistant("2026-08-05T12:01:00Z", usage: #""input_tokens":3"#,
                          blocks: #"[{"type":"text","text":"SENTINEL_RESPONSE"},{"type":"tool_use","name":"Edit","input":{"cmd":"SENTINEL_TOOL_INPUT"}}]"#),
            ])

        let batch = await ClaudeActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.sessions.map(\.projectName), ["safe-name"])
        let rendered = String(describing: batch)
        for forbidden in ["SENTINEL_PROMPT", "SENTINEL_RESPONSE", "SENTINEL_TOOL_INPUT",
                          "SENTINEL_USER", "SENTINEL_PARENT", "/Users/", "/work/"] {
            XCTAssertFalse(rendered.contains(forbidden), "leaked \(forbidden)")
        }
    }

    // MARK: - Fixtures

    private func installSanitizedFixture() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/activity-home/.claude/projects/-fixture/claude.jsonl")
        let destination = home.appendingPathComponent(
            ".claude/projects/-fixture/claude.jsonl")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        // Writing the bytes avoids copying the source fixture's macOS hidden
        // file flag, which would make `.skipsHiddenFiles` correctly ignore it.
        try Data(contentsOf: source).write(to: destination, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: since.addingTimeInterval(60)],
                                              ofItemAtPath: destination.path)
    }

    @discardableResult
    private func writeSession(relative: String, lines: [String], modifiedAt: Date? = nil,
                              under root: URL? = nil) throws -> URL {
        let base = root ?? home!
        let url = base.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(
            to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: modifiedAt ?? since.addingTimeInterval(60)],
            ofItemAtPath: url.path)
        return url
    }

    private func append(_ lines: [String], to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
        try FileManager.default.setAttributes([.modificationDate: since.addingTimeInterval(120)],
                                              ofItemAtPath: url.path)
    }

    private func replace(_ url: URL, with lines: [String]) throws {
        let temporary = home.appendingPathComponent("replacement-\(UUID().uuidString).jsonl")
        try (lines.joined(separator: "\n") + "\n").write(
            to: temporary, atomically: true, encoding: .utf8)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        try FileManager.default.setAttributes([.modificationDate: since.addingTimeInterval(180)],
                                              ofItemAtPath: url.path)
    }

    private func user(_ timestamp: String, content: String) -> String {
        #"{"type":"user","timestamp":"\#(timestamp)","message":{"content":\#(content)}}"#
    }

    /// A real Claude record carries the session's working directory at the top
    /// level. `cwd` is interpolated raw so a test can prove exactly what
    /// survives decoding.
    private func user(_ timestamp: String, content: String, cwd: String) -> String {
        #"{"type":"user","timestamp":"\#(timestamp)","cwd":\#(quoted(cwd)),"message":{"content":\#(content)}}"#
    }

    private func assistant(_ timestamp: String, usage: String, blocks: String) -> String {
        let usageBody = usage.isEmpty ? "{}" : "{\(usage)}"
        return #"{"type":"assistant","timestamp":"\#(timestamp)","message":{"usage":\#(usageBody),"content":\#(blocks)}}"#
    }

    private func quoted(_ value: String) -> String {
        let data = try! JSONEncoder().encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    private func segment(start: String, end: String, category: ActivityCategory,
                         confidence: ActivityConfidence, weight: Double?) -> ActivitySegmentEvidence {
        ActivitySegmentEvidence(provider: .claude,
                                startedAt: ISO8601.date(from: start)!,
                                endedAt: ISO8601.date(from: end)!,
                                category: category, confidence: confidence,
                                usageWeight: weight)
    }
}
