import Foundation
import XCTest
@testable import QuotaBar

final class CodexActivityEvidenceSourceTests: XCTestCase {
    private let since = ISO8601.date(from: "2026-08-05T00:00:00Z")!
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-codex-activity-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    func testSanitizedRolloutClassifiesRealTurnsAndRetainsOnlySafeEvidence() async throws {
        try installSanitizedFixture()

        let source = CodexActivityEvidenceSource()
        let batch = await source.scan(home: home, since: since)
        let state = await source.safeState()

        XCTAssertTrue(batch.succeeded)
        XCTAssertEqual(batch.filesOpened, 1)
        XCTAssertEqual(batch.segments, [
            segment(start: "2026-08-05T10:01:00Z", end: "2026-08-05T10:02:00Z",
                    category: .buildEdit, confidence: .medium, weight: 100),
            segment(start: "2026-08-05T10:04:00Z", end: "2026-08-05T10:05:00Z",
                    category: .reviewExplain, confidence: .medium, weight: 5),
        ])
        XCTAssertGreaterThanOrEqual(batch.linesSkipped, 3,
                                    "malformed and injected records must be accounted for")

        let retained = String(describing: batch)
        for forbidden in [
            "SENTINEL_CODEX_SESSION", "SENTINEL_DEVELOPER_INSTRUCTIONS",
            "SENTINEL_USER_PROMPT", "SENTINEL_TOOL_ARGUMENT", "SENTINEL_TOOL_RESULT",
            "SENTINEL_ASSISTANT_RESPONSE", "SENTINEL_SYSTEM_INSTRUCTION",
            "SENTINEL_DEVELOPER_TURN", "SENTINEL_INJECTED_INSTRUCTIONS",
            "SENTINEL_ENVIRONMENT", "SENTINEL_REASONING", "SENTINEL_IMAGE_URL",
            "SENTINEL_COMMAND", "SENTINEL_CALL_ID",
            "/Users/fixture/private-project", "apply_patch",
            "Implement the codex adapter", "Review the privacy boundary",
        ] {
            XCTAssertFalse(retained.contains(forbidden), "unsafe value leaked: \(forbidden)")
        }
        XCTAssertEqual(state.pendingSegmentCount, 1)
        XCTAssertEqual(state.retainedCursorCount, 1)
    }

    func testOnlyPerTurnUsageBecomesAWeightAndCumulativeTotalsAreIgnored() async throws {
        _ = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-usage.jsonl",
            lines: [
                user("2026-08-05T11:00:00Z", text: "Implement the parser"),
                tokenCount("2026-08-05T11:01:00Z",
                           info: #"{"total_token_usage":{"input_tokens":900,"output_tokens":900}}"#),
                user("2026-08-05T11:02:00Z", text: "Review the outcome"),
                tokenCount("2026-08-05T11:03:00Z",
                           info: #"{"last_token_usage":{"input_tokens":4,"output_tokens":6}}"#),
            ])

        let batch = await CodexActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.segments.map(\.usageWeight), [nil, 10],
                       "a session-cumulative total is not a comparable per-segment weight")
        XCTAssertEqual(batch.segments.map(\.endedAt), [
            ISO8601.date(from: "2026-08-05T11:01:00Z")!,
            ISO8601.date(from: "2026-08-05T11:03:00Z")!,
        ], "usage events are timing evidence even when they carry no usable weight")
    }

    func testAssistantOutputAndToolPayloadsNeverStartOrClassifyASegment() async throws {
        _ = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-assistant.jsonl",
            lines: [
                #"{"timestamp":"2026-08-05T11:10:00Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Debug the crash for the user"}]}}"#,
                #"{"timestamp":"2026-08-05T11:11:00Z","type":"response_item","payload":{"type":"function_call","name":"shell","arguments":"{\"command\":\"implement everything\"}"}}"#,
                #"{"timestamp":"2026-08-05T11:12:00Z","type":"response_item","payload":{"type":"function_call_output","output":"Plan the architecture and design"}}"#,
            ])

        let batch = await CodexActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertTrue(batch.segments.isEmpty,
                      "only a real user turn may open a segment")
    }

    func testToolNamesAreBoundedAndInfluenceClassificationWithinTheLimit() async throws {
        let filler = (0..<ActivityAttributionLimits.maximumToolNamesPerSegment).map {
            call("2026-08-05T11:2\($0 % 10):00Z", name: "read")
        }
        _ = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-tools.jsonl",
            lines: [user("2026-08-05T11:20:00Z", text: "Implement and research options")]
                + filler
                + [call("2026-08-05T11:30:00Z", name: "apply_patch")])

        let batch = await CodexActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.segments.map(\.category), [.unclassified],
                       "the tool name beyond the cap must not influence classification")
    }

    func testIndividualToolNamesAreBoundedBeforeClassification() {
        let value = String(repeating: "x", count: 200) + "SENTINEL_TOOL_SUFFIX"

        let bounded = CodexActivityEvidenceSource.boundedToolName(value)

        XCTAssertEqual(bounded?.count, 200)
        XCTAssertFalse(bounded?.contains("SENTINEL_TOOL_SUFFIX") == true)
        XCTAssertEqual(CodexActivityEvidenceSource.boundedToolName("shell"), "shell")
        XCTAssertNil(CodexActivityEvidenceSource.boundedToolName(""))
    }

    func testUserTextIsBoundedBeforeClassification() async throws {
        let prompt = String(repeating: "x",
                            count: ActivityAttributionLimits.maximumUserTextCharacters)
            + " implement"
        _ = try writeRollout(relative: ".codex/sessions/2026/08/05/rollout-text.jsonl",
                             lines: [user("2026-08-05T12:10:00Z", text: prompt)])

        let batch = await CodexActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.segments.map(\.category), [.unclassified],
                       "intent beyond the text ceiling must not be inspected")
    }

    func testIncrementalScansUpdateOnlySafePendingEvidenceAndResetReplaysIt() async throws {
        let file = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-incremental.jsonl",
            lines: [
                user("2026-08-05T13:00:00Z", text: "Implement the parser"),
                call("2026-08-05T13:01:00Z", name: "apply_patch"),
            ])
        let source = CodexActivityEvidenceSource()

        let first = await source.scan(home: home, since: since)
        try append([tokenCount("2026-08-05T13:02:00Z",
                               info: #"{"last_token_usage":{"input_tokens":7}}"#)],
                   to: file)
        let updated = await source.scan(home: home, since: since)
        try append([user("2026-08-05T13:03:00Z", text: "Explain what changed")], to: file)
        let nextTurn = await source.scan(home: home, since: since)
        let unchanged = await source.scan(home: home, since: since)
        await source.reset()
        let replayed = await source.scan(home: home, since: since)

        XCTAssertEqual(first.segments, [
            segment(start: "2026-08-05T13:00:00Z", end: "2026-08-05T13:01:00Z",
                    category: .buildEdit, confidence: .medium, weight: nil),
        ])
        XCTAssertEqual(updated.segments, [
            segment(start: "2026-08-05T13:00:00Z", end: "2026-08-05T13:02:00Z",
                    category: .buildEdit, confidence: .medium, weight: 7),
        ])
        XCTAssertEqual(nextTurn.segments.map(\.category), [.buildEdit, .reviewExplain])
        XCTAssertTrue(unchanged.segments.isEmpty)
        XCTAssertEqual(unchanged.filesOpened, 0)
        XCTAssertEqual(replayed.segments.count, 2)
    }

    func testUsageOverflowPermanentlyPoisonsSegmentWeight() async throws {
        _ = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-overflow.jsonl",
            lines: [
                user("2026-08-05T14:00:00Z", text: "Implement overflow handling"),
                tokenCount("2026-08-05T14:01:00Z",
                           info: #"{"last_token_usage":{"input_tokens":1e308}}"#),
                tokenCount("2026-08-05T14:02:00Z",
                           info: #"{"last_token_usage":{"output_tokens":1e308}}"#),
                tokenCount("2026-08-05T14:03:00Z",
                           info: #"{"last_token_usage":{"input_tokens":7}}"#),
            ])

        let batch = await CodexActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.segments.count, 1)
        XCTAssertNil(batch.segments.first?.usageWeight,
                     "later valid usage must not resurrect a poisoned partial total")
    }

    func testNegativeAndNonNumericUsageValuesAreRejected() async throws {
        _ = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-bad-usage.jsonl",
            lines: [
                user("2026-08-05T14:10:00Z", text: "Implement the guard"),
                tokenCount("2026-08-05T14:11:00Z",
                           info: #"{"last_token_usage":{"input_tokens":-5,"output_tokens":"nine"}}"#),
            ])

        let batch = await CodexActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.segments.map(\.usageWeight), [nil])
    }

    func testPendingStateIsClearedWhenFileIdentityIsReplaced() async throws {
        let file = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-replaced.jsonl",
            lines: [user("2026-08-05T15:00:00Z", text: "Implement the old feature")])
        let source = CodexActivityEvidenceSource()
        _ = await source.scan(home: home, since: since)
        try replace(file, with: [user("2026-08-05T15:10:00Z", text: "Debug the replacement crash")])

        let replacement = await source.scan(home: home, since: since)

        XCTAssertEqual(replacement.segments.map(\.category), [.debugTest])
        XCTAssertEqual(replacement.segments.map(\.startedAt),
                       [ISO8601.date(from: "2026-08-05T15:10:00Z")!])
    }

    func testPendingStateIsClearedAfterSameIdentityTruncation() async throws {
        let file = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-truncated.jsonl",
            lines: [user("2026-08-05T15:20:00Z",
                         text: "Implement " + String(repeating: "old", count: 200))])
        let source = CodexActivityEvidenceSource()
        _ = await source.scan(home: home, since: since)
        XCTAssertEqual(truncate(file.path, 0), 0)
        try append([user("2026-08-05T15:30:00Z", text: "Review the replacement")], to: file)

        let replacement = await source.scan(home: home, since: since)

        XCTAssertEqual(replacement.segments.map(\.category), [.reviewExplain])
        XCTAssertEqual(replacement.segments.map(\.startedAt),
                       [ISO8601.date(from: "2026-08-05T15:30:00Z")!])
    }

    func testCandidateFilesAreBoundedNewestFirstWithPathTieBreak() async throws {
        let base = ISO8601.date(from: "2026-08-05T16:00:00Z")!
        for index in 0...ActivityAttributionLimits.candidateFilesPerSource {
            let text = index == ActivityAttributionLimits.candidateFilesPerSource
                ? "Debug the failing test"
                : "Implement item \(index)"
            _ = try writeRollout(
                relative: String(format: ".codex/sessions/2026/08/05/rollout-%02d.jsonl", index),
                lines: [user(String(format: "2026-08-05T16:%02d:00Z", index), text: text)],
                modifiedAt: base.addingTimeInterval(TimeInterval(index)))
        }

        let batch = await CodexActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.segments.count,
                       ActivityAttributionLimits.candidateFilesPerSource)
        XCTAssertEqual(batch.segments.first?.category, .debugTest,
                       "newest candidates must be inspected first")

        let tieHome = home.appendingPathComponent("tie-home", isDirectory: true)
        try FileManager.default.createDirectory(at: tieHome, withIntermediateDirectories: true)
        _ = try writeRollout(relative: ".codex/sessions/2026/08/05/rollout-b.jsonl",
                             lines: [user("2026-08-05T17:00:00Z", text: "Debug the crash")],
                             modifiedAt: base, under: tieHome)
        _ = try writeRollout(relative: ".codex/sessions/2026/08/05/rollout-a.jsonl",
                             lines: [user("2026-08-05T17:00:00Z", text: "Implement the feature")],
                             modifiedAt: base, under: tieHome)

        let tied = await CodexActivityEvidenceSource().scan(home: tieHome, since: since)
        XCTAssertEqual(tied.segments.map(\.category), [.buildEdit, .debugTest])
    }

    func testSegmentsPerFileAreCapped() async throws {
        let lines = (0...ActivityAttributionLimits.maximumSegmentsPerFile).map { index in
            user("2026-08-05T18:00:00Z", text: "Implement item \(index)")
        }
        _ = try writeRollout(relative: ".codex/sessions/2026/08/05/rollout-many.jsonl",
                             lines: lines)

        let batch = await CodexActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.segments.count,
                       ActivityAttributionLimits.maximumSegmentsPerFile)
        XCTAssertGreaterThan(batch.linesSkipped, 0)
    }

    /// Same cold-start rule as Claude: a first-seen rollout larger than one
    /// refresh is seeded at a record boundary near its end rather than refused
    /// forever, and the pre-opt-in backlog is skipped.
    func testFirstSeenOversizedRolloutIsSeededToItsTailAndSucceeds() async throws {
        // ~2 KB per record, so the file passes the ceiling in a few thousand
        // lines and its 2 MB tail stays under the per-file segment cap.
        let padded = "Review the old backlog " + String(repeating: "x", count: 2_000)
        let filler = Array(repeating: user("2026-08-05T18:50:00Z", text: padded),
                           count: 3_000)
        let file = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-oversized.jsonl",
            lines: filler + [user("2026-08-05T19:00:00Z", text: "Implement recovery")])
        let size = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
        XCTAssertGreaterThan(size, ActivityAttributionLimits.transcriptTailBytes,
                             "sanity: the fixture must exceed one refresh ceiling")

        let batch = await CodexActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertTrue(batch.succeeded)
        XCTAssertLessThanOrEqual(batch.bytesRead,
                                 ActivityAttributionLimits.transcriptTailBytes)
        XCTAssertEqual(batch.segments.last?.category, .buildEdit)
        XCTAssertLessThan(batch.segments.count, filler.count)
    }

    func testTrackedRolloutGrowingPastTheCeilingStillFailsClosed() async throws {
        let file = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-burst.jsonl",
            lines: [user("2026-08-05T19:10:00Z", text: "Implement the start")])
        let source = CodexActivityEvidenceSource()
        let first = await source.scan(home: home, since: since)
        let padded = "Debug the burst " + String(repeating: "x", count: 2_000)
        try append(Array(repeating: user("2026-08-05T19:11:00Z", text: padded),
                         count: 1_500),
                   to: file)

        let burst = await source.scan(home: home, since: since)

        XCTAssertTrue(first.succeeded)
        XCTAssertFalse(burst.succeeded)
        XCTAssertTrue(burst.segments.isEmpty)
        XCTAssertEqual(burst.bytesRead, 0)
    }

    func testReaderFailureMarksBatchUnsuccessfulWithoutEvidence() async throws {
        _ = try writeRollout(relative: ".codex/sessions/2026/08/05/rollout-failure.jsonl",
                             lines: [user("2026-08-05T20:00:00Z", text: "Implement this")])
        let source = CodexActivityEvidenceSource(
            reader: IncrementalActivityJSONLReader(failureInjection: .read))

        let batch = await source.scan(home: home, since: since)

        XCTAssertFalse(batch.succeeded)
        XCTAssertTrue(batch.segments.isEmpty)
        XCTAssertEqual(batch.filesOpened, 1)
        XCTAssertEqual(batch.bytesRead, 0)
    }

    func testNonRolloutFilesOldFilesAndSymlinksAreRejected() async throws {
        _ = try writeRollout(relative: ".codex/sessions/2026/08/05/rollout-old.jsonl",
                             lines: [user("2026-08-05T21:00:00Z", text: "Implement old")],
                             modifiedAt: since.addingTimeInterval(-1))
        _ = try writeRollout(relative: ".codex/sessions/2026/08/05/history.jsonl",
                             lines: [user("2026-08-05T21:01:00Z", text: "Implement history")])
        let target = try writeRollout(relative: "outside/rollout-target.jsonl",
                                      lines: [user("2026-08-05T21:02:00Z",
                                                   text: "Debug target")])
        let link = home.appendingPathComponent(
            ".codex/sessions/2026/08/05/rollout-link.jsonl")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let batch = await CodexActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertTrue(batch.succeeded)
        XCTAssertTrue(batch.segments.isEmpty)
        XCTAssertEqual(batch.filesOpened, 0)
    }

    // MARK: - Transient session evidence

    func testSessionEvidenceKeepsOnlyABoundedProjectDisplayName() async throws {
        let long = String(repeating: "a", count: 100)
        _ = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-named.jsonl",
            lines: [sessionMeta("2026-08-05T10:00:00Z",
                                cwd: "/Users/private/work/\(long)"),
                    user("2026-08-05T10:01:00Z", text: "Implement the parser")])

        let batch = await CodexActivityEvidenceSource().scan(home: home, since: since)

        let session = try XCTUnwrap(batch.sessions.first)
        XCTAssertEqual(session.projectName.count,
                       ActivitySessionEvidence.maximumProjectNameCharacters)
        XCTAssertEqual(session.projectName, String(long.prefix(80)))
        XCTAssertEqual(session.provider, .codex)
        XCTAssertEqual(session.category, .buildEdit)
        XCTAssertEqual(session.lastActivityAt,
                       ISO8601.date(from: "2026-08-05T10:01:00Z")!)
        let rendered = String(describing: batch)
        XCTAssertFalse(rendered.contains("/Users/private"))
        XCTAssertFalse(rendered.contains("SENTINEL_SESSION_ID"))
        XCTAssertFalse(rendered.contains("SENTINEL_INSTRUCTIONS"))
    }

    func testResetIssuesNewLaunchScopedSessionKeys() async throws {
        _ = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-keys.jsonl",
            lines: [sessionMeta("2026-08-05T10:10:00Z", cwd: "/tmp/fixture-project"),
                    user("2026-08-05T10:11:00Z", text: "Implement it")])
        let source = CodexActivityEvidenceSource()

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

    /// Codex discloses its working directory once, in the opening record. A
    /// later incremental read sees only new turns, and the session must stay
    /// attributable to the project it already named.
    func testTheProjectNameSurvivesAnIncrementalReadThatSeesNoSessionMeta()
        async throws {
        let file = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-incremental.jsonl",
            lines: [sessionMeta("2026-08-05T10:20:00Z", cwd: "/tmp/stable-project"),
                    user("2026-08-05T10:21:00Z", text: "Implement it")])
        let source = CodexActivityEvidenceSource()

        let firstBatch = await source.scan(home: home, since: since)
        let first = try XCTUnwrap(firstBatch.sessions.first)
        try append([user("2026-08-05T10:22:00Z", text: "Review it")], to: file)
        let secondBatch = await source.scan(home: home, since: since)
        let second = try XCTUnwrap(secondBatch.sessions.first)

        XCTAssertEqual(second.projectName, "stable-project")
        XCTAssertEqual(first.sessionKey, second.sessionKey)
        XCTAssertEqual(second.category, .reviewExplain)
        XCTAssertEqual(second.lastActivityAt,
                       ISO8601.date(from: "2026-08-05T10:22:00Z")!)
    }

    func testRolloutsWithoutAUsableWorkingDirectoryEmitNoSession() async throws {
        _ = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-missing.jsonl",
            lines: [user("2026-08-05T10:30:00Z", text: "Implement missing")])
        _ = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-nonstring.jsonl",
            lines: [#"{"timestamp":"2026-08-05T10:31:00Z","type":"session_meta","payload":{"cwd":42}}"#,
                    user("2026-08-05T10:32:00Z", text: "Implement nonstring")])
        _ = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-root.jsonl",
            lines: [sessionMeta("2026-08-05T10:33:00Z", cwd: "/"),
                    user("2026-08-05T10:34:00Z", text: "Implement root")])
        _ = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-huge.jsonl",
            lines: [sessionMeta("2026-08-05T10:35:00Z",
                                cwd: "/" + String(repeating: "b", count: 5_000)),
                    user("2026-08-05T10:36:00Z", text: "Implement huge")])

        let batch = await CodexActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertTrue(batch.sessions.isEmpty,
                      "a missing, non-string, empty or oversized cwd is not evidence")
        XCTAssertEqual(batch.segments.count, 4,
                       "but the turns themselves are still classified")
    }

    func testSessionsAreNewestFirstAndCappedWithCursorsAndKeysEvictedTogether()
        async throws {
        let base = ISO8601.date(from: "2026-08-05T11:00:00Z")!
        let count = ActivitySessionEvidence.maximumSessionsPerSource + 5
        for index in 0..<count {
            _ = try writeRollout(
                relative: String(format: ".codex/sessions/2026/08/05/rollout-%02d.jsonl",
                                 index),
                lines: [sessionMeta(String(format: "2026-08-05T11:%02d:00Z", index),
                                    cwd: String(format: "/tmp/project-%02d", index)),
                        user(String(format: "2026-08-05T11:%02d:30Z", index),
                             text: "Implement many")],
                modifiedAt: base.addingTimeInterval(TimeInterval(index)))
        }
        let source = CodexActivityEvidenceSource()

        let batch = await source.scan(home: home, since: since)
        let state = await source.safeState()

        XCTAssertEqual(batch.sessions.count,
                       ActivitySessionEvidence.maximumSessionsPerSource)
        XCTAssertEqual(batch.sessions.map(\.lastActivityAt),
                       batch.sessions.map(\.lastActivityAt).sorted(by: >),
                       "newest activity first")
        XCTAssertEqual(state.sessionCount, state.retainedCursorCount,
                       "sessions are evicted with the same candidate set as cursors")
    }

    /// A rotated rollout is a different session even though its path did not
    /// change, so it must not inherit the old session's key or project name.
    func testFileRotationStartsANewSession() async throws {
        let file = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-rotated.jsonl",
            lines: [sessionMeta("2026-08-05T10:55:00Z", cwd: "/tmp/old-project"),
                    user("2026-08-05T10:56:00Z", text: "Implement the old")])
        let source = CodexActivityEvidenceSource()

        let firstBatch = await source.scan(home: home, since: since)
        let first = try XCTUnwrap(firstBatch.sessions.first)
        try replace(file, with: [
            sessionMeta("2026-08-05T10:57:00Z", cwd: "/tmp/new-project"),
            user("2026-08-05T10:58:00Z", text: "Debug the new"),
        ])
        let secondBatch = await source.scan(home: home, since: since)
        let second = try XCTUnwrap(secondBatch.sessions.first)

        XCTAssertEqual(first.projectName, "old-project")
        XCTAssertEqual(second.projectName, "new-project")
        XCTAssertNotEqual(first.sessionKey, second.sessionKey)
        XCTAssertEqual(secondBatch.sessions.count, 1,
                       "the replaced generation leaves nothing behind")
    }

    func testNoRawRolloutValueSurvivesInAnEmittedBatch() async throws {
        _ = try writeRollout(
            relative: ".codex/sessions/2026/08/05/rollout-sentinels.jsonl",
            lines: [
                sessionMeta("2026-08-05T12:00:00Z",
                            cwd: "/Users/SENTINEL_USER/work/SENTINEL_PARENT/safe-name"),
                user("2026-08-05T12:01:00Z", text: "Implement SENTINEL_PROMPT"),
                #"{"timestamp":"2026-08-05T12:02:00Z","type":"response_item","payload":{"type":"function_call","name":"shell","arguments":"{\"command\":\"SENTINEL_COMMAND\"}"}}"#,
                #"{"timestamp":"2026-08-05T12:03:00Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"SENTINEL_RESPONSE"}]}}"#,
            ])

        let batch = await CodexActivityEvidenceSource().scan(home: home, since: since)

        XCTAssertEqual(batch.sessions.map(\.projectName), ["safe-name"])
        let rendered = String(describing: batch)
        for forbidden in ["SENTINEL_PROMPT", "SENTINEL_RESPONSE", "SENTINEL_COMMAND",
                          "SENTINEL_SESSION_ID", "SENTINEL_INSTRUCTIONS",
                          "SENTINEL_USER", "SENTINEL_PARENT", "/Users/", "/work/"] {
            XCTAssertFalse(rendered.contains(forbidden), "leaked \(forbidden)")
        }
    }

    // MARK: - Fixtures

    private func installSanitizedFixture() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(
                "Fixtures/activity-home/.codex/sessions/2026/08/05/rollout-activity-fixture.jsonl")
        let destination = home.appendingPathComponent(
            ".codex/sessions/2026/08/05/rollout-activity-fixture.jsonl")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(contentsOf: source).write(to: destination, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: since.addingTimeInterval(60)],
                                              ofItemAtPath: destination.path)
    }

    @discardableResult
    private func writeRollout(relative: String, lines: [String], modifiedAt: Date? = nil,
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

    private func user(_ timestamp: String, text: String) -> String {
        #"{"timestamp":"\#(timestamp)","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":\#(quoted(text))}]}}"#
    }

    /// A rollout opens with `session_meta`, which is where Codex discloses its
    /// working directory. `cwd` is interpolated raw so a test can prove exactly
    /// what survives decoding; `id` and `instructions` must stay ignored.
    private func sessionMeta(_ timestamp: String, cwd: String) -> String {
        #"{"timestamp":"\#(timestamp)","type":"session_meta","payload":{"id":"SENTINEL_SESSION_ID","cwd":\#(quoted(cwd)),"instructions":"SENTINEL_INSTRUCTIONS"}}"#
    }

    private func call(_ timestamp: String, name: String) -> String {
        #"{"timestamp":"\#(timestamp)","type":"response_item","payload":{"type":"function_call","name":"\#(name)","arguments":"{}"}}"#
    }

    private func tokenCount(_ timestamp: String, info: String) -> String {
        #"{"timestamp":"\#(timestamp)","type":"event_msg","payload":{"type":"token_count","info":\#(info)}}"#
    }

    private func quoted(_ value: String) -> String {
        let data = try! JSONEncoder().encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    private func segment(start: String, end: String, category: ActivityCategory,
                         confidence: ActivityConfidence,
                         weight: Double?) -> ActivitySegmentEvidence {
        ActivitySegmentEvidence(provider: .codex,
                                startedAt: ISO8601.date(from: start)!,
                                endedAt: ISO8601.date(from: end)!,
                                category: category, confidence: confidence,
                                usageWeight: weight)
    }
}
