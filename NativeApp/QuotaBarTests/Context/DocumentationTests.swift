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

    // MARK: - Activity Breakdown

    func testPrivacyPageDocumentsActivityBreakdownContract() throws {
        let privacy = try repoFile("docs/privacy.md")
        let normalized = privacy.replacingOccurrences(of: "\n", with: " ")

        XCTAssertTrue(privacy.contains("Activity Breakdown"))
        XCTAssertTrue(privacy.contains("~/.claude/projects/**/*.jsonl"))
        XCTAssertTrue(privacy.contains("rollout-*.jsonl"))
        // Its own consent, not one inherited from Context or Continuity.
        XCTAssertTrue(normalized.contains("separate opt-in")
                      || normalized.contains("its own opt-in"),
                      "privacy.md must say the activity consent is separate")
        XCTAssertTrue(normalized.contains("never stored or sent"))
        XCTAssertTrue(normalized.contains("14 days"))
        XCTAssertTrue(normalized.contains("classified on this Mac")
                      || normalized.contains("classification happens on this Mac")
                      || normalized.contains("locally"))
        XCTAssertTrue(normalized.contains("deletes")
                      || normalized.contains("deleted"),
                      "privacy.md must state what opting out deletes")
    }

    func testDocumentationRefusesToClaimExactOrJudgementalAttribution() throws {
        for name in ["docs/privacy.md", "docs/support.md", "docs/trust.md",
                     "docs/provider-support.md", "README.md"] {
            let text = try repoFile(name).lowercased()
            for forbidden in ["track exact usage by task", "ai productivity",
                              "know which work was successful",
                              "productivity score"] {
                XCTAssertFalse(text.contains(forbidden),
                               "\(name) makes the unsupportable claim \"\(forbidden)\"")
            }
        }
    }

    func testProviderSupportPageRecordsWhoCanAndCannotBeClassified() throws {
        let support = try repoFile("docs/provider-support.md")
        XCTAssertTrue(support.contains("Activity Breakdown"))
        let normalized = support.replacingOccurrences(of: "\n", with: " ")
        XCTAssertTrue(normalized.contains("Grok"))
        XCTAssertTrue(normalized.contains("Gemini"))
        XCTAssertTrue(normalized.contains("Unclassified"),
                      "unsupported providers must be documented as Unclassified")
    }

    func testTrustPageDocumentsTheActivityVerificationCommands() throws {
        let trust = try repoFile("docs/trust.md")
        XCTAssertTrue(trust.contains("Activity Breakdown"))
        // The commands a sceptical reader can actually run.
        XCTAssertTrue(trust.contains("ActivitySegmentEvidence"))
        XCTAssertTrue(trust.contains("activity_attribution"))
        XCTAssertTrue(trust.contains("DiagnosticsExporter"))
        XCTAssertTrue(trust.contains("URLSession"),
                      "trust.md must show the activity code adds no network call")
    }

    func testSupportPageExplainsHowToReadAndDeleteTheBreakdown() throws {
        let support = try repoFile("docs/support.md")
        XCTAssertTrue(support.contains("Activity Breakdown"))
        XCTAssertTrue(support.contains("Delete activity history"))
        XCTAssertTrue(support.contains("Unclassified"))
    }

    /// The source-level guarantees the documentation claims. Written against
    /// the code rather than the prose so a future edit cannot make the docs
    /// true by weakening the implementation.
    func testActivitySourceCodeKeepsThePromisesTheDocumentationMakes() throws {
        let models = try repoFile(
            "NativeApp/QuotaBar/Activity/ActivityAttributionModels.swift")
        let evidence = try XCTUnwrap(models.range(of: "struct ActivitySegmentEvidence")
            .map { models[$0.lowerBound...] })
        let body = String(evidence.prefix(while: { $0 != "}" }))
        for forbidden in ["text", "prompt", "path", "session", "command", "tool"] {
            XCTAssertFalse(body.lowercased().contains(forbidden),
                           "ActivitySegmentEvidence must not carry \(forbidden)")
        }

        // Code only: the file's own comment naming these exclusions must not
        // be read as a violation of them.
        let diagnostics = try repoFile(
            "NativeApp/QuotaBar/Services/DiagnosticsExporter.swift")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        for forbidden in ["ActivityCategory", "quotaDelta", "coverage",
                          "segmentCount", "breakdowns"] {
            XCTAssertFalse(diagnostics.contains(forbidden),
                           "diagnostics must not export \(forbidden)")
        }
    }
}
