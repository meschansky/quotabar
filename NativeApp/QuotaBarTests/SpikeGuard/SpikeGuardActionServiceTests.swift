import XCTest
@testable import QuotaBar

/// The clipboard is a surface QuotaBar cannot take anything back from, so the
/// only thing Spike Guard may put there is one aggregate sentence.
@MainActor
final class SpikeGuardActionServiceTests: XCTestCase {

    private final class FakeClipboard: ClipboardWriting {
        var texts: [String] = []
        var shouldSucceed = true
        func replace(with text: String) -> Bool {
            guard shouldSucceed else { return false }
            texts.append(text)
            return true
        }
    }

    private func alternative(_ provider: ProviderID = .codex) -> RankedProvider {
        RankedProvider(provider: provider, capacityHours: 4, approximate: false,
                       estimated: false)
    }

    func testCopiedGuidanceIsAggregateOnlyAndMatchesTheCard() {
        let clipboard = FakeClipboard()
        let service = SpikeGuardActionService(clipboard: clipboard)

        XCTAssertTrue(service.copySwitchGuidance(from: .claude,
                                                 to: alternative()))

        XCTAssertEqual(clipboard.texts, [
            "Pause new Claude work and continue in Codex; "
                + "QuotaBar shows safer capacity there.",
        ])
        // The card's own text, so the two can never drift apart.
        XCTAssertEqual(clipboard.texts.first,
                       SpikeGuardPresentation.copyGuidance(from: .claude,
                                                           to: .codex))
    }

    func testNothingIsCopiedWhenTheClipboardRefuses() {
        let clipboard = FakeClipboard()
        clipboard.shouldSucceed = false
        let service = SpikeGuardActionService(clipboard: clipboard)

        XCTAssertFalse(service.copySwitchGuidance(from: .codex,
                                                  to: alternative(.claude)))
        XCTAssertTrue(clipboard.texts.isEmpty)
    }

    /// The guarantee is structural: the service accepts a provider pair and
    /// nothing else, so no project, session or path can reach the pasteboard
    /// even by mistake.
    func testTheGuidanceNamesNoProjectForAnyProviderPair() {
        let clipboard = FakeClipboard()
        let service = SpikeGuardActionService(clipboard: clipboard)

        for source in [ProviderID.claude, .codex] {
            for target in ProviderID.allCases where target != source {
                service.copySwitchGuidance(from: source,
                                           to: alternative(target))
            }
        }

        for text in clipboard.texts {
            XCTAssertFalse(text.contains("/"), text)
            XCTAssertFalse(text.localizedCaseInsensitiveContains("session"), text)
            XCTAssertFalse(text.localizedCaseInsensitiveContains("project"), text)
        }
    }
}
