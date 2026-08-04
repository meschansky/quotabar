import XCTest
@testable import QuotaBar

/// Parsers only: no home directory, no network, no Keychain. Fixtures are
/// sanitized shapes with invented values, and their expected results are
/// computed by the Python reference implementation.
final class ProviderParserTests: XCTestCase {

    private struct ProviderCases: Decodable {
        struct Windows: Decodable { let expected: [UsageWindow] }
        struct Snapshot: Decodable {
            struct Expected: Decodable {
                let windows: [UsageWindow]
                let timestamp: String
            }
            let expected: Expected
        }
        struct Gemini: Decodable { let today: String; let expected: Int }
        struct Timestamp: Decodable { let text: String; let expected: Double }

        let claude: Windows
        let codex: Snapshot
        let grok: Snapshot
        let gemini: Gemini
        let isoTimestamps: [Timestamp]

        enum CodingKeys: String, CodingKey {
            case claude, codex, grok, gemini
            case isoTimestamps = "iso_timestamps"
        }
    }

    private func fixture(_ name: String, _ ext: String) throws -> Data {
        let bundle = Bundle(for: type(of: self))
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: ext),
                                "\(name).\(ext) is not in the test bundle")
        return try Data(contentsOf: url)
    }

    private func lines(_ name: String) throws -> [String] {
        let text = String(decoding: try fixture(name, "jsonl"), as: UTF8.self)
        return text.split(separator: "\n").map(String.init)
    }

    private func cases() throws -> ProviderCases {
        try JSONDecoder.llmUsage.decode(ProviderCases.self,
                                        from: fixture("provider-cases", "json"))
    }

    private func assertWindows(_ got: [UsageWindow], _ want: [UsageWindow],
                               _ message: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(got.map(\.label), want.map(\.label), message,
                       file: file, line: line)
        for (got, want) in zip(got, want) {
            XCTAssertEqual(got.usedPercent, want.usedPercent, accuracy: 1e-9,
                           "\(message): \(got.label) percent", file: file, line: line)
            switch (got.resetsAt, want.resetsAt) {
            case (nil, nil):
                break
            case let (a?, b?):
                XCTAssertEqual(a.timeIntervalSince1970, b.timeIntervalSince1970,
                               accuracy: 1e-6, "\(message): \(got.label) reset",
                               file: file, line: line)
            default:
                XCTFail("\(message): \(got.label) reset presence differs",
                        file: file, line: line)
            }
        }
    }

    // MARK: - Timestamps

    // Grok writes microseconds; ISO8601DateFormatter alone truncates to
    // milliseconds, which would drift every reset time it parses.
    func testTimestampsParseToTheSameInstantAsTheReference() throws {
        for testCase in try cases().isoTimestamps {
            let parsed = try XCTUnwrap(ISO8601.date(from: testCase.text), testCase.text)
            XCTAssertEqual(parsed.timeIntervalSince1970, testCase.expected,
                           accuracy: 1e-6, testCase.text)
        }
    }

    func testUnparseableTimestampsAreNil() {
        XCTAssertNil(ISO8601.date(from: ""))
        XCTAssertNil(ISO8601.date(from: "yesterday"))
        XCTAssertNil(ISO8601.date(from: "2026-13-45T99:99:99Z"))
    }

    // MARK: - Claude

    func testClaudeWindowsMatchTheReference() throws {
        let windows = try ClaudeProvider.parseUsage(data: fixture("claude-usage", "json"))
        assertWindows(windows, try cases().claude.expected, "claude")
        XCTAssertEqual(windows.map(\.label), ["5h", "week", "opus"])
        XCTAssertFalse(windows.contains { $0.approximate })
    }

    func testClaudeIgnoresWindowsItDoesNotRecognise() throws {
        let data = Data(#"{"five_hour": {"utilization": 5}, "brand_new": {"utilization": 9}}"#.utf8)
        let windows = try ClaudeProvider.parseUsage(data: data)
        XCTAssertEqual(windows.map(\.label), ["5h"])
        XCTAssertNil(windows[0].resetsAt, "a window may report no reset time")
    }

    func testClaudeRejectsAResponseWithNoKnownWindows() {
        assertInvalidPayload {
            try ClaudeProvider.parseUsage(data: Data(#"{"unknown": {}}"#.utf8))
        }
        assertInvalidPayload {
            try ClaudeProvider.parseUsage(data: Data("not json".utf8))
        }
        assertInvalidPayload {
            try ClaudeProvider.parseUsage(data: Data("[]".utf8))
        }
    }

    // MARK: - Codex

    func testCodexReadsTheNewestSnapshotInTheLog() throws {
        let snapshot = try CodexProvider.parseSession(lines: lines("codex-session"))
        let expected = try cases().codex.expected
        assertWindows(snapshot.windows, expected.windows, "codex")
        // The fixture holds an older snapshot first; the newest must win.
        XCTAssertEqual(snapshot.windows.first?.usedPercent, 11.0)
        XCTAssertEqual(snapshot.recordedAt,
                       ISO8601.date(from: expected.timestamp))
    }

    func testCodexWindowLabels() {
        XCTAssertEqual(CodexProvider.windowLabel(minutes: 10_080), "week")
        XCTAssertEqual(CodexProvider.windowLabel(minutes: 300), "5h")
        XCTAssertEqual(CodexProvider.windowLabel(minutes: 60), "1h")
        XCTAssertEqual(CodexProvider.windowLabel(minutes: 180), "3h")
        XCTAssertEqual(CodexProvider.windowLabel(minutes: 30), "30m")
        XCTAssertEqual(CodexProvider.windowLabel(minutes: 0), "0m")
    }

    func testCodexSkipsUnparseableAndIrrelevantLines() throws {
        var noisy = try lines("codex-session")
        noisy.append("{\"payload\": {\"type\": \"message\"}}")
        noisy.append("{ truncated mid-writ")
        let snapshot = try CodexProvider.parseSession(lines: noisy)
        XCTAssertEqual(snapshot.windows.first?.usedPercent, 11.0)
    }

    func testCodexReportsAnInvalidPayloadRatherThanCrashing() {
        assertInvalidPayload { try CodexProvider.parseSession(lines: []) }
        assertInvalidPayload { try CodexProvider.parseSession(lines: ["{}", "nope"]) }
        // A schema change that renames the rate-limit block.
        assertInvalidPayload {
            try CodexProvider.parseSession(
                lines: [#"{"payload": {"rateLimits": {"primary": {"used_percent": 1}}}}"#])
        }
        // Present but with no usable percentage.
        assertInvalidPayload {
            try CodexProvider.parseSession(
                lines: [#"{"payload": {"rate_limits": {"primary": {"window_minutes": 300}}}}"#])
        }
    }

    // MARK: - Grok

    func testGrokReadsTheNewestBillingLine() throws {
        let snapshot = try GrokProvider.parseBilling(lines: lines("grok-log"))
        let expected = try cases().grok.expected
        assertWindows(snapshot.windows, expected.windows, "grok")
        XCTAssertEqual(snapshot.windows.first?.usedPercent, 33.0, "newest line wins")
        XCTAssertEqual(snapshot.recordedAt, ISO8601.date(from: expected.timestamp))
    }

    func testGrokLabelsANonWeeklyPeriodAsQuota() throws {
        let line = #"""
        {"ts": "2026-08-02T14:36:13.424Z", "msg": "billing: fetched credits config", "ctx": {"config": {"creditUsagePercent": 7.5, "currentPeriod": {"type": "USAGE_PERIOD_TYPE_MONTHLY", "end": "2026-09-01T00:00:00Z"}}}}
        """#
        let snapshot = try GrokProvider.parseBilling(lines: [line])
        XCTAssertEqual(snapshot.windows.first?.label, "quota")
    }

    func testGrokToleratesAMissingPeriod() throws {
        let line = #"{"ts": "2026-08-02T14:36:13.424Z", "msg": "billing: fetched credits config", "ctx": {"config": {"creditUsagePercent": 7.5}}}"#
        let snapshot = try GrokProvider.parseBilling(lines: [line])
        XCTAssertEqual(snapshot.windows.first?.label, "quota")
        XCTAssertNil(snapshot.windows.first?.resetsAt)
    }

    func testGrokReportsAnInvalidPayloadRatherThanCrashing() {
        assertInvalidPayload { try GrokProvider.parseBilling(lines: []) }
        assertInvalidPayload {
            try GrokProvider.parseBilling(lines: ["billing: fetched credits config but not json"])
        }
        assertInvalidPayload {
            try GrokProvider.parseBilling(lines: ["a line with no billing marker at all"])
        }
        // Schema change: the percentage moves or is renamed.
        assertInvalidPayload {
            try GrokProvider.parseBilling(
                lines: [#"{"msg": "billing: fetched credits config", "ctx": {"config": {"usage": 33}}}"#])
        }
    }

    // MARK: - Gemini

    func testGeminiCountsTodaysUserRequests() throws {
        let entries = try JSONDecoder.llmUsage.decode([GeminiLogEntry].self,
                                                      from: fixture("gemini-logs", "json"))
        let expected = try cases().gemini
        XCTAssertEqual(GeminiProvider.countRequests(logs: [entries],
                                                    localDay: expected.today),
                       expected.expected)
        XCTAssertEqual(GeminiProvider.countRequests(logs: [], localDay: expected.today), 0)
        XCTAssertEqual(GeminiProvider.countRequests(logs: [entries, entries],
                                                    localDay: expected.today),
                       expected.expected * 2, "every session log counts")
    }

    func testGeminiWindowIsAlwaysApproximate() {
        let now = Date(timeIntervalSince1970: 1_785_715_200)
        let window = GeminiProvider.window(requestCount: 250, cap: 1_000, now: now)
        XCTAssertEqual(window.label, "~day")
        XCTAssertTrue(window.approximate)
        XCTAssertEqual(window.usedPercent, 25)
    }

    func testGeminiUsageIsCappedAtOneHundredPercent() {
        let now = Date(timeIntervalSince1970: 1_785_715_200)
        XCTAssertEqual(GeminiProvider.window(requestCount: 5_000, cap: 1_000,
                                             now: now).usedPercent, 100)
        // A nonsensical cap must not divide by zero.
        XCTAssertEqual(GeminiProvider.window(requestCount: 1, cap: 0,
                                             now: now).usedPercent, 100)
    }

    func testGeminiResetsAtTheNextLocalMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        let now = Date(timeIntervalSince1970: 1_785_715_200)   // 2026-08-03 05:30 IST
        let midnight = try XCTUnwrap(
            GeminiProvider.nextLocalMidnight(after: now, calendar: calendar))
        XCTAssertTrue(midnight > now)
        let components = calendar.dateComponents([.hour, .minute, .second], from: midnight)
        XCTAssertEqual(components.hour, 0)
        XCTAssertEqual(components.minute, 0)
        XCTAssertEqual(components.second, 0)
        XCTAssertLessThanOrEqual(midnight.timeIntervalSince(now), 24 * 3_600.0)
    }

    func testGeminiLocalDayMatchesTheLogTimestampFormat() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        XCTAssertEqual(
            GeminiProvider.localDay(for: Date(timeIntervalSince1970: 1_785_715_200),
                                    calendar: calendar),
            "2026-08-03")
        // An hour earlier is still the previous day in UTC.
        XCTAssertEqual(
            GeminiProvider.localDay(for: Date(timeIntervalSince1970: 1_785_711_600),
                                    calendar: calendar),
            "2026-08-02")
    }

    // MARK: - Helper

    private func assertInvalidPayload(file: StaticString = #filePath, line: UInt = #line,
                                      _ body: () throws -> Any) {
        do {
            _ = try body()
            XCTFail("expected ProviderError.invalidPayload", file: file, line: line)
        } catch let error as ProviderError {
            guard case .invalidPayload = error else {
                return XCTFail("expected invalidPayload, got \(error)", file: file, line: line)
            }
        } catch {
            XCTFail("expected ProviderError, got \(error)", file: file, line: line)
        }
    }
}
