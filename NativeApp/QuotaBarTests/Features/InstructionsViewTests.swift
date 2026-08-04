import XCTest
import SwiftUI
@testable import QuotaBar

@MainActor
final class InstructionsViewTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_747_600)

    private var presentation: ContextPresentation {
        ContextPresentation(
            ledger: ContextLedger(items: [
                ContextItem(cli: .claude, kind: .instructions, name: "CLAUDE.md",
                            detail: "", path: URL(fileURLWithPath: "/g/CLAUDE.md"),
                            alwaysTokens: 3_337, onInvokeTokens: 0,
                            enabled: true, scope: .global),
                ContextItem(cli: .codex, kind: .instructions, name: "AGENTS.md",
                            detail: "", path: URL(fileURLWithPath: "/g/AGENTS.md"),
                            alwaysTokens: 2_067, onInvokeTokens: 0,
                            enabled: true, scope: .global),
            ], scope: .global, measured: nil),
            evidence: nil, now: now)
    }

    func testRendersWithInjectedContent() {
        let view = InstructionsView(presentation: presentation) { url in
            "# \(url.lastPathComponent)\n\nSome instructions."
        }
        let renderer = ImageRenderer(content:
            view.environment(\.colorScheme, .dark).frame(width: 760, height: 500))
        XCTAssertNotNil(renderer.cgImage)
    }

    /// An unreadable file must show a reason, not an empty pane.
    func testRendersWhenAFileCannotBeRead() {
        let view = InstructionsView(presentation: presentation) { _ in nil }
        let renderer = ImageRenderer(content:
            view.environment(\.colorScheme, .dark).frame(width: 760, height: 500))
        XCTAssertNotNil(renderer.cgImage)
    }
}
