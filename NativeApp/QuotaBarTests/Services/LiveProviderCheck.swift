import XCTest
@testable import QuotaBar

/// Reads the real local sources so the native numbers can be compared against
/// the Python reference's `--json` output.
///
/// Skipped unless the sentinel file exists, because it touches the user's own
/// credentials, logs and network. It prints only percentages, reset times and
/// status — never a token, a path or any session content.
///
/// Enable for one run with `touch /tmp/quotabar-live-check`, and remove it
/// afterwards. A sentinel rather than an environment variable because xcodebuild
/// does not pass its environment through to the test runner.
final class LiveProviderCheck: XCTestCase {

    static let sentinel = "/tmp/quotabar-live-check"

    private var isEnabled: Bool {
        FileManager.default.fileExists(atPath: Self.sentinel)
    }

    private func report(_ snapshot: UsageSnapshot) {
        let windows = snapshot.windows.map { window in
            let reset = window.resetsAt.map {
                String(format: "%.0f", $0.timeIntervalSince1970)
            } ?? "none"
            return "\(window.label)=\(String(format: "%.4f", window.usedPercent))%"
                + " resets_at=\(reset)"
                + (window.approximate ? " (approx)" : "")
        }
        print("LIVE \(snapshot.provider.rawValue) status=\(snapshot.status.rawValue) "
              + windows.joined(separator: " | "))
    }

    private func check(_ provider: any UsageProvider) async throws {
        try XCTSkipUnless(isEnabled, "touch \(Self.sentinel) to run the live check")
        let state = await provider.detect()
        print("LIVE \(provider.id.rawValue) detect=\(state)")
        do {
            report(try await provider.fetchUsage(now: Date()))
        } catch {
            // "Please log in" and "not installed" are states of the user's
            // machine, not defects, so the check reports them and moves on.
            print("LIVE \(provider.id.rawValue) error="
                  + UsageCoordinator.safeMessage(for: error))
        }
    }

    func testLiveCodex() async throws { try await check(CodexProvider()) }
    func testLiveGrok() async throws { try await check(GrokProvider()) }
    func testLiveGemini() async throws { try await check(GeminiProvider()) }
    func testLiveClaude() async throws { try await check(ClaudeProvider()) }

    func testLiveOpenDesign() async throws {
        try await check(OpenDesignProvider())
    }
}
