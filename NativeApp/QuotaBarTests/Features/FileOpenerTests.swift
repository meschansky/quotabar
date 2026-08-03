import XCTest
@testable import QuotaBar

/// Covers what is safe to test without ever launching a real application:
/// display-name derivation, the nil-handler guard that keeps `open()` from
/// triggering a system "choose an application" panel, and the row label for
/// every state a scanned file can be in.
final class FileOpenerTests: XCTestCase {

    // MARK: - trimAppSuffix (the ".app" trimming `name(of:)` relies on)

    func testTrimsTheAppSuffixWhenPresent() {
        XCTAssertEqual(FileOpener.trimAppSuffix("Visual Studio Code.app"), "Visual Studio Code")
    }

    func testLeavesNamesWithoutTheAppSuffixUnchanged() {
        // CFBundleDisplayName-derived names ("Code") never carry ".app"; this
        // path must not truncate them the way the ".app" branch would.
        XCTAssertEqual(FileOpener.trimAppSuffix("Code"), "Code")
    }

    func testDoesNotMangleAnAppNameThatMerelyContainsTheWordApp() {
        // A blunt "contains .app" check would wrongly truncate this; only a
        // trailing ".app" may be dropped.
        XCTAssertEqual(FileOpener.trimAppSuffix("Appleseed"), "Appleseed")
    }

    // MARK: - canOpen (the nil-handler guard)

    func testOpeningIsRefusedWithNoHandler() {
        XCTAssertFalse(FileOpener.canOpen(handler: nil),
                       "a nil handler must never be allowed through to open() — that is exactly what triggers the system 'choose an application' panel")
    }

    func testOpeningIsAllowedOnceAHandlerIsFound() {
        XCTAssertTrue(FileOpener.canOpen(handler: URL(fileURLWithPath: "/Applications/TextEdit.app")))
    }

    // MARK: - openTitle: the three states a row can be in

    func testTitleWhenAHandlerIsFound() {
        let title = FileOpener.openTitle(
            handler: URL(fileURLWithPath: "/Applications/Visual Studio Code.app"),
            fileExists: true)
        XCTAssertEqual(title, "Open in Visual Studio Code")
    }

    func testTitleWhenNoHandlerIsFoundButTheFileStillExists() {
        let title = FileOpener.openTitle(handler: nil, fileExists: true)
        XCTAssertEqual(title, "No app is set to open this file")
    }

    func testTitleWhenTheFileNoLongerExists() {
        let title = FileOpener.openTitle(handler: nil, fileExists: false)
        XCTAssertEqual(title, "This file no longer exists")
    }

    /// A dozen `.mcpServer` rows can share one config path; the title must
    /// name that file rather than repeat "Open in <App>" on every row with
    /// no hint they all lead to the same place.
    func testTitleNamesTheSharedConfigForMCPRowsInsteadOfTheApp() {
        let title = FileOpener.openTitle(
            handler: URL(fileURLWithPath: "/Applications/Visual Studio Code.app"),
            fileExists: true, sharedConfigName: "~/.claude.json")
        XCTAssertEqual(title, "Open ~/.claude.json")
    }

    /// Even for a shared-config row, a missing handler must still fall back
    /// to the generic no-handler wording, not silently claim the file opens
    /// somewhere.
    func testSharedConfigNameIsIgnoredWithNoHandler() {
        let title = FileOpener.openTitle(handler: nil, fileExists: false,
                                         sharedConfigName: "~/.claude.json")
        XCTAssertEqual(title, "This file no longer exists")
    }
}
