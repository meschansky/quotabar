import XCTest
import SwiftUI
@testable import QuotaBar

@MainActor
final class ContextViewTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_747_600)

    private var presentation: ContextPresentation {
        ContextPresentation(
            ledger: ContextLedger(items: [
                ContextItem(cli: .claude, kind: .skill, name: "alpha",
                            detail: "Does the alpha thing.",
                            path: URL(fileURLWithPath: "/a"),
                            alwaysTokens: 40, onInvokeTokens: 900,
                            enabled: true, scope: .global),
                ContextItem(cli: .codex, kind: .mcpServer, name: "supabase",
                            detail: "", path: URL(fileURLWithPath: "/b"),
                            alwaysTokens: 0, onInvokeTokens: 0,
                            enabled: true, scope: .global, costUnmeasurable: true),
            ], scope: .global, measured: nil),
            evidence: nil, now: now)
    }

    /// Renders offscreen: proves the views lay out with real data and no
    /// running app, the same check the README snapshot uses.
    func testOverviewRenders() {
        let renderer = ImageRenderer(content:
            ContextOverviewView(presentation: presentation)
                .environment(\.colorScheme, .dark).frame(width: 700))
        XCTAssertNotNil(renderer.cgImage)
    }

    func testListFiltersToOneKind() {
        let filtered = presentation.rows.filter { $0.item.kind == .mcpServer }
        XCTAssertEqual(filtered.map(\.name), ["supabase"])

        let renderer = ImageRenderer(content:
            ContextListView(presentation: presentation, kind: .mcpServer,
                            title: "MCP servers")
                .environment(\.colorScheme, .dark).frame(width: 700, height: 400))
        XCTAssertNotNil(renderer.cgImage)
    }
}
