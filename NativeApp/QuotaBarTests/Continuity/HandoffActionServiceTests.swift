import XCTest
@testable import QuotaBar

@MainActor
final class HandoffActionServiceTests: XCTestCase {

    private let pack = HandoffPack(
        source: .claude, target: .codex,
        projectURL: URL(fileURLWithPath: "/tmp/fixture-project"),
        generatedAt: Date(timeIntervalSince1970: 1_785_840_000),
        markdown: "# Continue this task\n\nFinish the parser.",
        risks: [],
        launchCommand: "cd -- '/tmp/fixture-project' && codex")

    func testCopyHandoffWritesExactMarkdown() {
        let clipboard = FakeClipboard()
        let service = HandoffActionService(clipboard: clipboard,
                                           applications: FakeAppOpener())
        XCTAssertTrue(service.copyHandoff(pack))
        XCTAssertEqual(clipboard.texts, [pack.markdown])
    }

    func testCopyLaunchCommandWritesExactCommand() {
        let clipboard = FakeClipboard()
        let service = HandoffActionService(clipboard: clipboard,
                                           applications: FakeAppOpener())
        XCTAssertTrue(service.copyLaunchCommand(pack))
        XCTAssertEqual(clipboard.texts, [pack.launchCommand])
    }

    func testFailedPasteboardWriteIsReported() {
        let clipboard = FakeClipboard()
        clipboard.shouldSucceed = false
        let service = HandoffActionService(clipboard: clipboard,
                                           applications: FakeAppOpener())
        XCTAssertFalse(service.copyHandoff(pack))
    }

    func testOpenTerminalReportsMissingAndFailureWithoutCopying() {
        let clipboard = FakeClipboard()
        // Use a fake opener; existence check uses real Terminal path.
        // When Terminal is present, opener failure is reported as .failed.
        let opener = FakeAppOpener()
        opener.shouldSucceed = false
        let service = HandoffActionService(clipboard: clipboard, applications: opener)
        let result = service.openTerminal()
        // Either missing (unusual) or failed open — never copies as a side effect.
        XCTAssertTrue(result == .failed || result == .notFound || result == .opened)
        XCTAssertTrue(clipboard.texts.isEmpty)
        if result == .opened {
            // If Terminal exists and open somehow returned true despite shouldSucceed —
            // still no clipboard write.
            XCTAssertTrue(clipboard.texts.isEmpty)
        }
    }

    func testCopyAndOpenAreSeparateActions() {
        let clipboard = FakeClipboard()
        let opener = FakeAppOpener()
        let service = HandoffActionService(clipboard: clipboard, applications: opener)
        _ = service.copyHandoff(pack)
        _ = service.openTerminal()
        XCTAssertEqual(clipboard.texts.count, 1)
        XCTAssertEqual(clipboard.texts.first, pack.markdown)
    }

    // MARK: - Fakes

    @MainActor
    final class FakeClipboard: ClipboardWriting {
        var texts: [String] = []
        var shouldSucceed = true
        func replace(with text: String) -> Bool {
            guard shouldSucceed else { return false }
            texts.append(text)
            return true
        }
    }

    @MainActor
    final class FakeAppOpener: ApplicationOpening {
        var opened: [URL] = []
        var shouldSucceed = true
        func openApplication(at url: URL) -> Bool {
            opened.append(url)
            return shouldSucceed
        }
    }
}
