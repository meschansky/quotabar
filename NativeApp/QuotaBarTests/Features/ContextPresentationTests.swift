import XCTest
@testable import QuotaBar

final class ContextPresentationTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_747_600)

    private func ledger(measured: MeasuredStartup?) -> ContextLedger {
        ContextLedger(items: [
            ContextItem(cli: .claude, kind: .instructions, name: "CLAUDE.md",
                        detail: "", path: URL(fileURLWithPath: "/c"),
                        alwaysTokens: 3_337, onInvokeTokens: 0,
                        enabled: true, scope: .global),
            ContextItem(cli: .claude, kind: .mcpServer, name: "drawio",
                        detail: "", path: URL(fileURLWithPath: "/m"),
                        alwaysTokens: 0, onInvokeTokens: 0,
                        enabled: true, scope: .global, costUnmeasurable: true),
            ContextItem(cli: .claude, kind: .mcpServer, name: "stale",
                        detail: "", path: URL(fileURLWithPath: "/m"),
                        alwaysTokens: 0, onInvokeTokens: 0,
                        enabled: true, scope: .global, costUnmeasurable: true),
        ], scope: .global, measured: measured)
    }

    /// Measured figures carry no tilde. Estimated ones do. The distinction is
    /// the product's whole credibility.
    func testMeasuredHeadlineIsNotMarkedApproximate() {
        let p = ContextPresentation(
            ledger: ledger(measured: MeasuredStartup(cli: .claude, tokens: 70_752,
                                                     at: now)),
            evidence: nil, now: now)
        XCTAssertEqual(p.headline, "70.7k tokens last session")
        XCTAssertFalse(p.headline.contains("~"))
    }

    func testEstimatedHeadlineIsMarkedApproximate() {
        let p = ContextPresentation(ledger: ledger(measured: nil),
                                    evidence: nil, now: now)
        XCTAssertEqual(p.headline, "~3.3k tokens before you type")
        XCTAssertTrue(p.headline.hasPrefix("~"))
    }

    /// An MCP server's cost is unknown, and saying so is the honest option —
    /// never "0 tok", which would read as a real measurement.
    func testUnmeasurableItemsSaySoRatherThanShowingZero() throws {
        let p = ContextPresentation(ledger: ledger(measured: nil),
                                    evidence: nil, now: now)
        let row = try XCTUnwrap(p.rows.first { $0.name == "drawio" })
        XCTAssertEqual(row.costText, "not measurable")
    }

    /// The flip side of the above: a genuinely measurable item must NOT be
    /// swept into "not measurable" just because the flag defaults wrong.
    func testMeasurableItemsShowTokenCountNotUnmeasurable() throws {
        let p = ContextPresentation(ledger: ledger(measured: nil),
                                    evidence: nil, now: now)
        let row = try XCTUnwrap(p.rows.first { $0.name == "CLAUDE.md" })
        XCTAssertEqual(row.costText, "~3.3k tok")
        XCTAssertNotEqual(row.costText, "not measurable")
    }

    func testFlagsServersUnusedInThirtyDays() async {
        var evidence = SessionEvidence.Summary()
        evidence.lastUsed["mcp:drawio"] = now.addingTimeInterval(-3 * 86_400)
        evidence.lastUsed["mcp:stale"] = now.addingTimeInterval(-40 * 86_400)

        let p = ContextPresentation(ledger: ledger(measured: nil),
                                    evidence: evidence, now: now)
        XCTAssertEqual(p.unusedServers.map(\.name), ["stale"])
        XCTAssertEqual(p.advisorLine, "1 MCP server unused in 30 days")
    }

    /// A server with no usage record at all (never seen, not merely stale)
    /// must still be flagged once evidence is on — absence of a record for
    /// that key is real signal, unlike the whole-scanner-off case below.
    func testServerNeverSeenInEvidenceIsFlaggedUnused() {
        var evidence = SessionEvidence.Summary()
        evidence.lastUsed["mcp:drawio"] = now.addingTimeInterval(-3 * 86_400)
        // "stale" has no entry at all.

        let p = ContextPresentation(ledger: ledger(measured: nil),
                                    evidence: evidence, now: now)
        XCTAssertEqual(p.unusedServers.map(\.name), ["stale"])
    }

    func testMultipleUnusedServersPluralizeAdvisorLine() {
        var evidence = SessionEvidence.Summary()
        evidence.lastUsed["mcp:drawio"] = now.addingTimeInterval(-40 * 86_400)
        evidence.lastUsed["mcp:stale"] = now.addingTimeInterval(-40 * 86_400)

        let p = ContextPresentation(ledger: ledger(measured: nil),
                                    evidence: evidence, now: now)
        XCTAssertEqual(p.unusedServers.map(\.name).sorted(), ["drawio", "stale"])
        XCTAssertEqual(p.advisorLine, "2 MCP servers unused in 30 days")
    }

    /// Without evidence, nothing may be called unused — absence of a record is
    /// not evidence of absence of use.
    func testWithoutEvidenceNothingIsCalledUnused() {
        let p = ContextPresentation(ledger: ledger(measured: nil),
                                    evidence: nil, now: now)
        XCTAssertTrue(p.unusedServers.isEmpty)
        XCTAssertNil(p.advisorLine)
    }
}
