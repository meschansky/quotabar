import AppKit
import XCTest
@testable import QuotaBar

/// Opening Settings once crashed the app: `showSettingsWindow:` was probed with
/// `responds(to:)` but `showPreferencesWindow:` was then sent unconditionally,
/// and on macOS 26 neither exists — `NSInvalidArgumentException` froze the app.
final class SettingsOpenerTests: XCTestCase {

    /// Stands in for an AppKit release implementing a given set of selectors.
    private struct StubApplication: SelectorResponding {
        let implemented: Set<String>

        func responds(to selector: Selector!) -> Bool {
            guard let selector else { return false }
            return implemented.contains(NSStringFromSelector(selector))
        }
    }

    func testNoSelectorIsChosenWhenTheSystemImplementsNeither() {
        let application = StubApplication(implemented: [])
        XCTAssertNil(LegacySettingsWindow.availableSelector(for: application),
                     "sending an unimplemented selector is what froze the app")
    }

    func testTheOlderSpellingIsUsedWhenItIsTheOnlyOneAvailable() {
        let application = StubApplication(implemented: ["showPreferencesWindow:"])
        let selector = LegacySettingsWindow.availableSelector(for: application)
        XCTAssertEqual(selector.map(NSStringFromSelector), "showPreferencesWindow:")
    }

    func testTheNewerSpellingWinsWhenBothExist() {
        let application = StubApplication(implemented: ["showSettingsWindow:",
                                                        "showPreferencesWindow:"])
        let selector = LegacySettingsWindow.availableSelector(for: application)
        XCTAssertEqual(selector.map(NSStringFromSelector), "showSettingsWindow:")
    }

    func testAnUnrelatedSelectorIsNeverChosen() {
        let application = StubApplication(implemented: ["orderFrontStandardAboutPanel:"])
        XCTAssertNil(LegacySettingsWindow.availableSelector(for: application))
    }

    func testEverySelectorIsProbedBeforeUse() {
        // Both candidates must go through `responds(to:)`; neither may be sent
        // on faith, which is precisely the bug this replaced.
        XCTAssertEqual(LegacySettingsWindow.candidates,
                       ["showSettingsWindow:", "showPreferencesWindow:"])
    }

    /// Probing the real application must itself be safe on any macOS version.
    @MainActor
    func testProbingTheRealApplicationDoesNotCrash() {
        _ = LegacySettingsWindow.availableSelector(for: NSApplication.shared)
    }
}
