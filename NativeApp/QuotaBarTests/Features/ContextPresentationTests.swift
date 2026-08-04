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

    /// The on-invoke figure quoted in the subhead is itself a file-size
    /// estimate, same class of number as a row's costText — it must wear
    /// the same tilde, not ride along unmarked just because softer words
    /// surround it.
    func testEstimatedSubheadMarksOnInvokeFigureApproximate() {
        let items = [
            ContextItem(cli: .claude, kind: .instructions, name: "CLAUDE.md",
                        detail: "", path: URL(fileURLWithPath: "/c"),
                        alwaysTokens: 100, onInvokeTokens: 0,
                        enabled: true, scope: .global),
            ContextItem(cli: .claude, kind: .skill, name: "big-skill",
                        detail: "", path: URL(fileURLWithPath: "/s"),
                        alwaysTokens: 0, onInvokeTokens: 5_000,
                        enabled: true, scope: .global),
        ]
        let p = ContextPresentation(
            ledger: ContextLedger(items: items, scope: .global, measured: nil),
            evidence: nil, now: now)
        XCTAssertEqual(p.subhead, "Estimated from file sizes · ~5.0k more only if invoked")
    }

    /// Truncation boundaries: this is exactly the behaviour under scrutiny
    /// (a refactor back to rounding must not slip through unnoticed).
    func testCompactTruncatesAtThousandBoundaries() {
        XCTAssertEqual(ContextPresentation.compact(999), "999")
        XCTAssertEqual(ContextPresentation.compact(1_000), "1.0k")
        XCTAssertEqual(ContextPresentation.compact(1_049), "1.0k")
        XCTAssertEqual(ContextPresentation.compact(1_050), "1.0k")
        XCTAssertEqual(ContextPresentation.compact(99_949), "99.9k")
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

    /// Covers all three age branches (days / hours / "just now") plus the
    /// boundaries between them, and confirms lastUsedText is actually
    /// populated from evidence rather than always nil.
    func testLastUsedTextCoversDaysHoursAndJustNow() {
        var evidence = SessionEvidence.Summary()
        evidence.lastUsed["CLAUDE.md"] = now.addingTimeInterval(-2 * 86_400.0)       // 2d ago
        evidence.lastUsed["mcp:drawio"] = now.addingTimeInterval(-3 * 3_600.0)       // 3h ago
        evidence.lastUsed["mcp:stale"] = now.addingTimeInterval(-30)               // just now

        let p = ContextPresentation(ledger: ledger(measured: nil),
                                    evidence: evidence, now: now)

        XCTAssertEqual(p.rows.first { $0.name == "CLAUDE.md" }?.lastUsedText, "2d ago")
        XCTAssertEqual(p.rows.first { $0.name == "drawio" }?.lastUsedText, "3h ago")
        XCTAssertEqual(p.rows.first { $0.name == "stale" }?.lastUsedText, "just now")
    }

    /// Exactly 24h and exactly 1h are the rollover points between age()'s
    /// three branches.
    func testAgeAtDayAndHourBoundaries() {
        XCTAssertEqual(ContextPresentation.age(from: now.addingTimeInterval(-86_400), to: now), "1d ago")
        XCTAssertEqual(ContextPresentation.age(from: now.addingTimeInterval(-86_399), to: now), "23h ago")
        XCTAssertEqual(ContextPresentation.age(from: now.addingTimeInterval(-3_600), to: now), "1h ago")
        XCTAssertEqual(ContextPresentation.age(from: now.addingTimeInterval(-3_599), to: now), "just now")
    }

    /// With evidence off, no row claims a last-used time at all.
    func testLastUsedTextIsNilWithoutEvidence() {
        let p = ContextPresentation(ledger: ledger(measured: nil),
                                    evidence: nil, now: now)
        XCTAssertTrue(p.rows.allSatisfy { $0.lastUsedText == nil })
    }

    /// A server the user has already disabled must never show up in the
    /// "unused" advice — that would tell them to act on something they've
    /// already dealt with.
    func testDisabledServerIsNeverCountedAsUnused() {
        let items = [
            ContextItem(cli: .claude, kind: .mcpServer, name: "drawio",
                        detail: "", path: URL(fileURLWithPath: "/m"),
                        alwaysTokens: 0, onInvokeTokens: 0,
                        enabled: true, scope: .global, costUnmeasurable: true),
            ContextItem(cli: .claude, kind: .mcpServer, name: "off-already",
                        detail: "", path: URL(fileURLWithPath: "/m"),
                        alwaysTokens: 0, onInvokeTokens: 0,
                        enabled: false, scope: .global, costUnmeasurable: true),
        ]
        // Neither server has a usage record, so both would otherwise
        // qualify as "never seen" and be flagged.
        let evidence = SessionEvidence.Summary()

        let p = ContextPresentation(
            ledger: ContextLedger(items: items, scope: .global, measured: nil),
            evidence: evidence, now: now)

        XCTAssertEqual(p.unusedServers.map(\.name), ["drawio"])
        XCTAssertFalse(p.unusedServers.map(\.name).contains("off-already"))
    }

    func testFlagsServersUnusedInThirtyDays() async {
        var evidence = SessionEvidence.Summary()
        evidence.lastUsed["mcp:drawio"] = now.addingTimeInterval(-3 * 86_400.0)
        evidence.lastUsed["mcp:stale"] = now.addingTimeInterval(-40 * 86_400.0)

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
        evidence.lastUsed["mcp:drawio"] = now.addingTimeInterval(-3 * 86_400.0)
        // "stale" has no entry at all.

        let p = ContextPresentation(ledger: ledger(measured: nil),
                                    evidence: evidence, now: now)
        XCTAssertEqual(p.unusedServers.map(\.name), ["stale"])
    }

    func testMultipleUnusedServersPluralizeAdvisorLine() {
        var evidence = SessionEvidence.Summary()
        evidence.lastUsed["mcp:drawio"] = now.addingTimeInterval(-40 * 86_400.0)
        evidence.lastUsed["mcp:stale"] = now.addingTimeInterval(-40 * 86_400.0)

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

    // MARK: - Before the first scan

    /// Opening the page before the scan finishes used to show "~0 tok" over
    /// "Nothing of this kind is configured" — a confident answer the app had
    /// not worked out yet, and indistinguishable from a genuinely bare setup.
    func testAnUnscannedLedgerReportsNoTotalsRatherThanZero() {
        let empty = ContextLedger(items: [], scope: .global, measured: nil)
        let scanning = ContextPresentation(ledger: empty, evidence: nil,
                                           now: now, isScanning: true)

        XCTAssertEqual(scanning.alwaysTokensText, "—")
        XCTAssertEqual(scanning.onInvokeTokensText, "—")
        XCTAssertEqual(scanning.emptyText(cli: nil),
                       "Reading your CLI configuration…")
        XCTAssertEqual(scanning.captionText, "Reading your CLI configuration…")
    }

    /// A scan that finished and genuinely found nothing must still say so.
    func testAScannedButEmptyLedgerStillReportsZero() {
        let empty = ContextLedger(items: [], scope: .global, measured: nil)
        let scanned = ContextPresentation(ledger: empty, evidence: nil, now: now)

        XCTAssertFalse(scanned.isScanning)
        XCTAssertEqual(scanned.alwaysTokensText, "~0 tok")
        XCTAssertEqual(scanned.emptyText(cli: nil),
                       "Nothing of this kind is configured.")
        XCTAssertEqual(scanned.emptyText(cli: .claude),
                       "Claude has nothing of this kind.")
        XCTAssertEqual(scanned.captionText,
                       "Estimated from file sizes · measured when the CLI reports it")
    }

    /// The per-CLI filter must not override the fact that nothing is known yet.
    func testScanningOutranksThePerCLIEmptyMessage() {
        let scanning = ContextPresentation(
            ledger: ContextLedger(items: [], scope: .global, measured: nil),
            evidence: nil, now: now, isScanning: true)
        XCTAssertEqual(scanning.emptyText(cli: .claude),
                       "Reading your CLI configuration…")
    }
}
