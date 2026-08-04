import XCTest
@testable import QuotaBar

final class HandoffPackBuilderTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_840_000)
    private let project = URL(fileURLWithPath: "/tmp/fixture-project", isDirectory: true)
    private let builder = HandoffPackBuilder()

    func testExactMarkdownSectionOrderAndCapacityCopy() {
        let draft = HandoffDraft(
            objective: "Finish the parser.",
            previousState: "The domain tests pass.",
            userNotes: "Keep the public API stable.")
        let evidence = WorkspaceEvidence(
            branch: "continuity-mode",
            statusLines: ["M NativeApp/QuotaBar/Parser.swift"],
            diffStat: "Parser.swift | 10 ++++",
            lastCommitSubject: "feat: add parser domain",
            unavailableReason: nil)
        let suggestion = ContinuitySuggestion(
            sessionID: "s", source: .claude, target: .codex,
            targetCapacityHours: 7.8, targetRateEstimated: false,
            reason: .cannotFitTypicalFeature)

        let pack = builder.build(
            draft: draft,
            source: .claude,
            target: .codex,
            projectURL: project,
            evidence: evidence,
            suggestion: suggestion,
            risks: [],
            generatedAt: now)

        let markdown = pack.markdown
        XCTAssertTrue(markdown.hasPrefix("# Continue this task\n"))
        assertSectionOrder(markdown, [
            "# Continue this task",
            "## Safety first",
            "## Objective",
            "## Previous assistant state",
            "## Workspace evidence",
            "## User notes",
            "## Capacity context",
            "## First action",
        ])
        XCTAssertTrue(markdown.contains(
            "Work in the existing repository and read its nearest instruction files."))
        XCTAssertTrue(markdown.contains(
            "Preserve all uncommitted and untracked work. Do not reset, restore, clean, or overwrite it."))
        XCTAssertTrue(markdown.contains("Finish the parser."))
        XCTAssertTrue(markdown.contains("The domain tests pass."))
        XCTAssertTrue(markdown.contains("- Project: /tmp/fixture-project"))
        XCTAssertTrue(markdown.contains("- Branch: continuity-mode"))
        XCTAssertTrue(markdown.contains("- Last commit: feat: add parser domain"))
        XCTAssertTrue(markdown.contains("- M NativeApp/QuotaBar/Parser.swift"))
        XCTAssertTrue(markdown.contains("Keep the public API stable."))
        XCTAssertTrue(markdown.contains(
            "QuotaBar suggested moving from Claude to Codex because Claude may not have room for a typical feature; Codex has about 7.8 hours available."))
        XCTAssertTrue(markdown.contains(
            "This is a capacity estimate, not a model-quality judgment or a guarantee of completion."))
        XCTAssertEqual(pack.launchCommand, "cd -- '/tmp/fixture-project' && codex")
        XCTAssertEqual(pack.source, .claude)
        XCTAssertEqual(pack.target, .codex)
    }

    func testMissingBranchCleanTreeUnavailableGitEmptyExcerpts() {
        let draft = HandoffDraft(objective: "", previousState: "", userNotes: "")
        let evidence = WorkspaceEvidence(
            branch: nil, statusLines: [], diffStat: nil,
            lastCommitSubject: nil, unavailableReason: "Not a git repository")
        let pack = builder.build(
            draft: draft, source: .claude, target: .codex,
            projectURL: project, evidence: evidence, suggestion: nil,
            risks: [], generatedAt: now)
        XCTAssertTrue(pack.markdown.contains("Git evidence unavailable: Not a git repository"))
        XCTAssertFalse(pack.markdown.contains("- Branch:"))
        // Fully unavailable Git must not claim a clean working tree.

        let cleanEvidence = WorkspaceEvidence(
            branch: "main", statusLines: [], diffStat: nil,
            lastCommitSubject: nil, unavailableReason: nil)
        let cleanPack = builder.build(
            draft: draft, source: .claude, target: .codex,
            projectURL: project, evidence: cleanEvidence, suggestion: nil,
            risks: [], generatedAt: now)
        XCTAssertTrue(cleanPack.markdown.contains("Working tree is clean."))
    }

    func testMultilineNotesAndCharacterCap() {
        let long = String(repeating: "x", count: ContinuityLimits.maximumPackCharacters + 500)
        let draft = HandoffDraft(
            objective: long,
            previousState: "state",
            userNotes: "line1\nline2")
        let evidence = WorkspaceEvidence(
            branch: "main", statusLines: [], diffStat: nil,
            lastCommitSubject: nil, unavailableReason: nil)
        let pack = builder.build(
            draft: draft, source: .claude, target: .codex,
            projectURL: project, evidence: evidence, suggestion: nil,
            risks: [.possibleAPIKey], generatedAt: now)
        XCTAssertLessThanOrEqual(pack.markdown.count, ContinuityLimits.maximumPackCharacters)
        XCTAssertTrue(pack.markdown.contains("line1\nline2"))
        XCTAssertEqual(pack.risks, [.possibleAPIKey])
    }

    func testStableOutputAndBannedClaimsAbsent() {
        let draft = HandoffDraft(objective: "A", previousState: "B", userNotes: "C")
        let evidence = WorkspaceEvidence(
            branch: "main", statusLines: ["M a.swift"], diffStat: "a",
            lastCommitSubject: "s", unavailableReason: nil)
        let first = builder.build(
            draft: draft, source: .claude, target: .codex,
            projectURL: project, evidence: evidence, suggestion: nil,
            risks: [], generatedAt: now)
        let second = builder.build(
            draft: draft, source: .claude, target: .codex,
            projectURL: project, evidence: evidence, suggestion: nil,
            risks: [], generatedAt: now)
        XCTAssertEqual(first.markdown, second.markdown)

        let banned = ["best model", "smarter", "faster model", "will finish", "guaranteed"]
        for phrase in banned {
            XCTAssertFalse(first.markdown.localizedCaseInsensitiveContains(phrase), phrase)
        }
    }

    func testShellSingleQuoteEscapesEmbeddedQuotes() {
        let weird = URL(fileURLWithPath: "/tmp/it's-a-path", isDirectory: true)
        let pack = builder.build(
            draft: HandoffDraft(objective: "o", previousState: "p", userNotes: ""),
            source: .claude, target: .codex,
            projectURL: weird,
            evidence: WorkspaceEvidence(branch: nil, statusLines: [],
                                        diffStat: nil, lastCommitSubject: nil,
                                        unavailableReason: nil),
            suggestion: nil, risks: [], generatedAt: now)
        XCTAssertTrue(pack.launchCommand.contains("cd -- '/tmp/it'\\''s-a-path' && codex"))
    }

    func testForecastReasonUsesAboutTimeCopy() {
        let suggestion = ContinuitySuggestion(
            sessionID: "s", source: .claude, target: .codex,
            targetCapacityHours: 7.8, targetRateEstimated: false,
            reason: .forecastRunningOut(emptyIn: 24 * 60, leadTime: nil))
        let pack = builder.build(
            draft: HandoffDraft(objective: "o", previousState: "p", userNotes: ""),
            source: .claude, target: .codex,
            projectURL: project,
            evidence: WorkspaceEvidence(branch: "main", statusLines: [],
                                        diffStat: nil, lastCommitSubject: nil,
                                        unavailableReason: nil),
            suggestion: suggestion, risks: [], generatedAt: now)
        XCTAssertTrue(pack.markdown.contains("may run out"))
        XCTAssertFalse(pack.markdown.contains("will run out"))
    }

    // MARK: - Helpers

    private func assertSectionOrder(_ markdown: String, _ headers: [String]) {
        var searchFrom = markdown.startIndex
        for header in headers {
            guard let range = markdown.range(of: header, range: searchFrom..<markdown.endIndex)
            else {
                XCTFail("Missing section \(header)")
                return
            }
            searchFrom = range.upperBound
        }
    }
}
