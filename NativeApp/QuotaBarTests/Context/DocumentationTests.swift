import XCTest
@testable import QuotaBar

/// The privacy page is part of the product. A scanner that ships before its
/// disclosure is a broken promise, so the disclosure is testable.
final class DocumentationTests: XCTestCase {

    private func repoFile(_ name: String, file: StaticString = #filePath) throws -> String {
        // .../NativeApp/QuotaBarTests/Context/<this file>
        let root = URL(fileURLWithPath: "\(file)")
            .deletingLastPathComponent()   // Context
            .deletingLastPathComponent()   // QuotaBarTests
            .deletingLastPathComponent()   // NativeApp
            .deletingLastPathComponent()   // repo root
        return try String(contentsOf: root.appendingPathComponent(name),
                          encoding: .utf8)
    }

    func testPrivacyPageDocumentsEveryPathTheLedgerReads() throws {
        let privacy = try repoFile("docs/privacy.md")
        for path in ["~/.claude", "~/.codex", "~/.gemini", "~/.grok",
                     "~/.claude/projects"] {
            XCTAssertTrue(privacy.contains(path),
                          "privacy.md does not mention \(path)")
        }
    }

    func testPrivacyPageStatesTheScannerIsOptIn() throws {
        let privacy = try repoFile("docs/privacy.md").lowercased()
        XCTAssertTrue(privacy.contains("opt-in") || privacy.contains("off by default"))
    }

    /// The trap this branch's review caught once already: a blanket "we
    /// never read session logs unless you opt in" would be false, because
    /// Codex's rollout logs are read unconditionally (pre-dating this
    /// branch, for Codex's own usage numbers). The disclosure must scope the
    /// opt-in claim to Claude Code transcripts and call the Codex case out
    /// on its own, so a future edit can't quietly drop it.
    func testPrivacyPageDisclosesTheCodexRolloutCarveOut() throws {
        let privacy = try repoFile("docs/privacy.md")
        XCTAssertTrue(privacy.contains("rollout-*.jsonl"),
                      "privacy.md does not mention the Codex rollout log path")
        // Markdown soft-wraps prose across lines, so normalize whitespace
        // before matching the phrase rather than requiring it stay on one
        // physical line forever.
        let normalized = privacy.replacingOccurrences(of: "\n", with: " ")
        XCTAssertTrue(
            normalized.contains("whether or not the transcript-scanner setting"),
            "privacy.md does not scope the opt-in claim away from Codex's session logs")
    }

    func testTrustPageOffersAVerificationCommand() throws {
        let trust = try repoFile("docs/trust.md")
        XCTAssertTrue(trust.contains("Context Ledger"),
                      "trust.md has no section for the ledger")
    }

    func testPrivacyPageDocumentsContinuityModeContract() throws {
        let privacy = try repoFile("docs/privacy.md")
        XCTAssertTrue(privacy.contains("~/.claude/projects/**/*.jsonl"))
        XCTAssertTrue(privacy.contains("~/.codex/sessions/**/rollout-*.jsonl")
                      || privacy.contains("rollout-*.jsonl"))
        let lower = privacy.lowercased()
        XCTAssertTrue(lower.contains("off by default") || lower.contains("opt-in"))
        XCTAssertTrue(privacy.contains("Continuity Mode"))
        XCTAssertTrue(privacy.contains("held in memory")
                      || privacy.contains("Held in memory"))
        XCTAssertTrue(privacy.contains("never sent")
                      || privacy.contains("never send"))
        XCTAssertTrue(privacy.contains("Close the handoff preview")
                      || privacy.contains("close the preview")
                      || privacy.contains("dismiss the preview"))
        // Blanket claim must not remain unqualified for Continuity-off only.
        XCTAssertTrue(
            privacy.contains("With Continuity Mode **off**")
                || privacy.contains("With Continuity Mode off"),
            "privacy must scope the never-read claim to Continuity being off")
    }

    func testTrustPageDocumentsContinuityAccessCheck() throws {
        let trust = try repoFile("docs/trust.md")
        XCTAssertTrue(trust.contains("Continuity Mode"))
        XCTAssertTrue(trust.contains("access times") || trust.contains("access time"))
    }
}
