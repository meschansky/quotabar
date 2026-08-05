import Foundation
import XCTest
@testable import QuotaBar

/// Validates the Claude and Codex adapters against the real local formats on
/// this machine, without exposing any content.
///
/// Skipped unless explicitly asked for, so the normal suite never touches a
/// real transcript:
///
///     QUOTABAR_LIVE_ACTIVITY=1 xcodebuild test -scheme QuotaBar \
///       -only-testing:QuotaBarTests/LiveActivityFormatCheck
///
/// It prints counts, enum category names, and whether numeric weights were
/// present — never a prompt, response, command, path, session ID, tool
/// argument, or environment value.
final class LiveActivityFormatCheck: XCTestCase {

    /// A marker file rather than an environment variable: `xcodebuild` does not
    /// forward the shell environment into the test host process.
    ///
    ///     touch /tmp/quotabar-live-activity
    private func requireOptIn() throws {
        guard ProcessInfo.processInfo.environment["QUOTABAR_LIVE_ACTIVITY"] == "1"
                || FileManager.default.fileExists(
                    atPath: "/tmp/quotabar-live-activity")
        else {
            throw XCTSkip("create /tmp/quotabar-live-activity to scan real local logs")
        }
    }

    func testClaudeLiveFormat() async throws {
        try requireOptIn()
        try await report(source: ClaudeActivityEvidenceSource(), label: "claude")
    }

    func testCodexLiveFormat() async throws {
        try requireOptIn()
        try await report(source: CodexActivityEvidenceSource(), label: "codex")
    }

    private func report(source: some ActivityEvidenceSource, label: String) async {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let batch = await source.scan(home: home,
                                      since: Date().addingTimeInterval(-14 * 86_400))

        var counts: [ActivityCategory: Int] = [:]
        for segment in batch.segments {
            counts[segment.category, default: 0] += 1
        }
        let weighted = batch.segments.filter { $0.usageWeight != nil }.count
        let ordered = ActivityCategory.displayOrder
            .map { "\($0.rawValue)=\(counts[$0] ?? 0)" }
            .joined(separator: " ")

        print("""
            LIVE-\(label.uppercased()): succeeded=\(batch.succeeded) \
            files=\(batch.filesOpened) bytes=\(batch.bytesRead) \
            skipped=\(batch.linesSkipped) segments=\(batch.segments.count) \
            weighted=\(weighted) \(ordered)
            """)

        XCTAssertTrue(batch.succeeded,
                      "the live format must not make a batch unsuccessful")
    }
}
