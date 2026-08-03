import XCTest

/// Launches the app against canned fixtures so no real credential, log or
/// history is read.
///
/// macOS UI tests need the test runner granted Accessibility permission from an
/// interactive session; without it the runner hangs before connecting.
@MainActor
final class MenuBarSmokeTests: XCTestCase {

    private func launch(fixture: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiFixture", fixture]
        app.launch()
        return app
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testHealthyFixtureLaunchesAndStaysRunning() {
        let app = launch(fixture: "healthy")
        XCTAssertNotEqual(app.state, .notRunning)
    }

    func testMenuBarItemIsLabelledForVoiceOver() {
        let app = launch(fixture: "healthy")
        let item = app.statusItems.firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        XCTAssertTrue(item.label.contains("QuotaBar"),
                      "the status item must name the app; got \"\(item.label)\"")
    }

    func testPopoverListsEveryProvider() {
        let app = launch(fixture: "healthy")
        let item = app.statusItems.firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.click()

        for name in ["Claude", "Codex", "Grok", "Gemini"] {
            XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 5),
                          "\(name) row missing from the popover")
        }
    }

    func testAllErrorFixtureExplainsItselfRatherThanShowingZero() {
        let app = launch(fixture: "allError")
        let item = app.statusItems.firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        XCTAssertTrue(item.label.contains("no data"),
                      "got \"\(item.label)\"")
    }

    func testRefreshControlIsReachable() {
        let app = launch(fixture: "healthy")
        let item = app.statusItems.firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.click()
        XCTAssertTrue(app.buttons["Refresh"].waitForExistence(timeout: 5))
    }
}
