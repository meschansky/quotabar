import XCTest
@testable import QuotaBar

/// The Context page's tabs, stat cards and cost bars.
///
/// The rule this file exists to defend: with session scanning off, nothing may
/// be called unused — the third card must not appear at all.
final class ContextTabPresentationTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_747_600)

    private func item(_ cli: ProviderID, _ kind: ContextKind, _ name: String,
                      always: Int, onInvoke: Int = 0,
                      unmeasurable: Bool = false) -> ContextItem {
        ContextItem(cli: cli, kind: kind, name: name, detail: "~/\(name)",
                    path: URL(fileURLWithPath: "/\(name)"),
                    alwaysTokens: always, onInvokeTokens: onInvoke,
                    enabled: true, scope: .global,
                    costUnmeasurable: unmeasurable)
    }

    private var items: [ContextItem] {
        [item(.claude, .instructions, "CLAUDE.md", always: 8_300),
         item(.codex, .instructions, "AGENTS.md", always: 6_100),
         item(.claude, .skill, "superpowers", always: 4_900, onInvoke: 12_000),
         item(.claude, .skill, "pdf-tools", always: 3_300, onInvoke: 9_000),
         item(.claude, .skill, "commit-helper", always: 1_200, onInvoke: 3_100),
         item(.claude, .pluginSkill, "code-review", always: 2_800),
         item(.gemini, .instructions, "GEMINI.md", always: 1_900),
         item(.claude, .mcpServer, "github", always: 0, unmeasurable: true),
         item(.claude, .mcpServer, "postgres", always: 0, unmeasurable: true)]
    }

    private func presentation(
        evidence: SessionEvidence.Summary? = nil
    ) -> ContextPresentation {
        ContextPresentation(
            ledger: ContextLedger(items: items, scope: .global, measured: nil),
            evidence: evidence, now: now)
    }

    // MARK: - Tabs

    func testTheTabsMatchThePrototype() {
        XCTAssertEqual(ContextTab.allCases.map(\.label),
                       ["Largest", "Skills", "Plugins", "MCP servers",
                        "Instructions"])
    }

    /// "Largest" is the overview: the biggest always-loaded items, whatever
    /// kind they are, and never one whose cost cannot be measured.
    func testLargestRanksMeasurableItemsByCost() {
        let rows = presentation().tabRows(for: .largest)
        XCTAssertEqual(rows.map(\.row.name),
                       ["CLAUDE.md", "AGENTS.md", "superpowers", "pdf-tools",
                        "code-review"])
        XCTAssertFalse(rows.contains { $0.row.item.costUnmeasurable })
    }

    func testEachKindTabShowsOnlyThatKindLargestFirst() {
        XCTAssertEqual(presentation().tabRows(for: .skills).map(\.row.name),
                       ["superpowers", "pdf-tools", "commit-helper"])
        XCTAssertEqual(presentation().tabRows(for: .plugins).map(\.row.name),
                       ["code-review"])
        XCTAssertEqual(presentation().tabRows(for: .instructions).map(\.row.name),
                       ["CLAUDE.md", "AGENTS.md", "GEMINI.md"])
    }

    /// The bar is relative to the largest item in the tab you are looking at,
    /// so a small tab is not drawn as though everything in it were tiny.
    func testCostBarsScaleToTheLargestItemInTheirOwnTab() {
        let largest = presentation().tabRows(for: .largest)
        XCTAssertEqual(largest.first?.barFraction, 1.0)
        XCTAssertEqual(largest[1].barFraction, 6_100.0 / 8_300.0, accuracy: 0.001)

        let skills = presentation().tabRows(for: .skills)
        XCTAssertEqual(skills.first?.barFraction, 1.0,
                       "the biggest skill fills its own tab's bar")
    }

    /// An MCP server's cost genuinely is not measurable — it must never be
    /// drawn as a zero-length bar that reads as "free".
    func testUnmeasurableCostsGetNoBar() {
        let servers = presentation().tabRows(for: .mcpServers)
        XCTAssertEqual(servers.map(\.row.name), ["github", "postgres"])
        XCTAssertEqual(servers.map(\.barFraction), [0, 0])
        XCTAssertEqual(servers.first?.row.costText, "not measurable")
    }

    // MARK: - Per-CLI filter

    /// Four CLIs' worth of skills in one list is not a list anyone can read.
    func testATabCanBeNarrowedToOneCli() {
        XCTAssertEqual(presentation().tabRows(for: .skills, cli: .claude)
            .map(\.row.name), ["superpowers", "pdf-tools", "commit-helper"])
        XCTAssertEqual(presentation().tabRows(for: .instructions, cli: .gemini)
            .map(\.row.name), ["GEMINI.md"])
        XCTAssertEqual(presentation().tabRows(for: .instructions, cli: .codex)
            .map(\.row.name), ["AGENTS.md"])
    }

    func testNoFilterStillShowsEveryCli() {
        XCTAssertEqual(presentation().tabRows(for: .instructions).map(\.row.name),
                       ["CLAUDE.md", "AGENTS.md", "GEMINI.md"])
    }

    /// "Largest" is still the largest — of whatever you are looking at.
    func testTheLargestTabRespectsTheFilterToo() {
        XCTAssertEqual(presentation().tabRows(for: .largest, cli: .codex)
            .map(\.row.name), ["AGENTS.md"])
    }

    /// Filtered to one CLI, its own biggest item fills the bar. Otherwise a
    /// small provider's list would read as though everything in it were tiny.
    func testBarsRescaleToTheLargestItemInTheFilteredList() {
        let gemini = presentation().tabRows(for: .instructions, cli: .gemini)
        XCTAssertEqual(gemini.first?.barFraction, 1.0)

        let unfiltered = presentation().tabRows(for: .instructions)
        let geminiUnfiltered = unfiltered.first { $0.row.name == "GEMINI.md" }
        XCTAssertEqual(geminiUnfiltered?.barFraction ?? 0, 1_900.0 / 8_300.0,
                       accuracy: 0.001)
    }

    /// Only CLIs that actually have something in this tab are offered, so no
    /// chip leads to an empty list.
    func testOnlyClisPresentInTheTabAreOffered() {
        XCTAssertEqual(presentation().availableCLIs(for: .instructions),
                       [.claude, .codex, .gemini])
        XCTAssertEqual(presentation().availableCLIs(for: .skills), [.claude])
        XCTAssertEqual(presentation().availableCLIs(for: .mcpServers), [.claude])
    }

    func testAnEmptyTabOffersNoFilters() {
        let empty = ContextPresentation(
            ledger: ContextLedger(items: [], scope: .global, measured: nil),
            evidence: nil, now: now)
        XCTAssertTrue(empty.availableCLIs(for: .skills).isEmpty)
        XCTAssertTrue(empty.tabRows(for: .skills, cli: .claude).isEmpty)
    }

    // MARK: - Stat cards

    func testTheStatCardsReadFromTheLedgerNotTheHeadline() {
        let presentation = presentation()
        XCTAssertEqual(presentation.alwaysTokensText, "~28.5k tok")
        XCTAssertEqual(presentation.onInvokeTokensText, "~24.1k tok")
        XCTAssertEqual(presentation.firstCardLabel, "Before you type")
    }

    func testAMeasuredTotalDropsTheTildeAndRenamesTheCard() {
        let measured = ContextPresentation(
            ledger: ContextLedger(items: items, scope: .global,
                                  measured: MeasuredStartup(cli: .claude,
                                                            tokens: 12_300,
                                                            at: now)),
            evidence: nil, now: now)
        XCTAssertEqual(measured.alwaysTokensText, "12.3k tok")
        XCTAssertEqual(measured.firstCardLabel, "Last session")
    }

    /// With the scanner off there is no evidence of disuse, so the card that
    /// would accuse a server of being unused must not render at all.
    func testTheUnusedServersCardIsAbsentWithoutEvidence() {
        XCTAssertNil(presentation().unusedServersCountText)
        XCTAssertNil(presentation().advisorLine)
    }

    func testTheUnusedServersCardCountsOnlyWithEvidence() {
        let stale = now.addingTimeInterval(-40 * 86_400.0)
        let evidence = SessionEvidence.Summary(
            lastUsed: ["mcp:github": stale, "mcp:postgres": stale])
        let presentation = presentation(evidence: evidence)
        XCTAssertEqual(presentation.unusedServersCountText, "2")
        XCTAssertNotNil(presentation.advisorLine)
    }
}
