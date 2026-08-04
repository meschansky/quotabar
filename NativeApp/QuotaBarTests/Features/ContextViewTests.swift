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

    /// The page is reachable the instant the window opens, before any scan has
    /// finished, so its scanning state has to lay out too.
    func testTheScanningStateRenders() {
        let scanning = ContextPresentation(
            ledger: ContextLedger(items: [], scope: .global, measured: nil),
            evidence: nil, now: now, isScanning: true)
        let renderer = ImageRenderer(content:
            ContextOverviewView(presentation: scanning)
                .environment(\.colorScheme, .dark).frame(width: 700))
        XCTAssertNotNil(renderer.cgImage)
    }

    /// The five separate rail destinations became five tabs on one page, so
    /// every one of them has to lay out.
    func testEveryTabRenders() {
        for tab in ContextTab.allCases {
            let renderer = ImageRenderer(content:
                ContextOverviewView(presentation: presentation, initialTab: tab)
                    .environment(\.colorScheme, .dark)
                    .frame(width: 856, height: 600))
            XCTAssertNotNil(renderer.cgImage, "\(tab) failed to lay out")
        }
    }

    func testTheMcpTabFiltersToServers() {
        XCTAssertEqual(presentation.tabRows(for: .mcpServers).map(\.row.name),
                       ["supabase"])
    }
}
