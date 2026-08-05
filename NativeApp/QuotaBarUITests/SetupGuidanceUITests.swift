import XCTest

/// The dashboard tells a signed-out user what to run, and says nothing to a
/// signed-in one.
@MainActor
final class SetupGuidanceUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Reaches the dashboard through onboarding rather than the status item:
    /// a full menu bar can leave the item unhittable, which says nothing about
    /// the screen under test.
    private func openOverview(fixture: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiFixture", fixture, "-showOnboarding"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Private by design"]
            .waitForExistence(timeout: 10))
        app.buttons["Continue"].click()
        XCTAssertTrue(app.staticTexts["Choose your AI providers"]
            .waitForExistence(timeout: 5))
        app.buttons["Continue"].click()
        let open = app.buttons["Open Dashboard"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click()
        XCTAssertTrue(app.staticTexts["Overview"].waitForExistence(timeout: 10))
        return app
    }

    func testSignedOutProviderIsToldWhatToRun() {
        let app = openOverview(fixture: "allError")
        let instruction = app.staticTexts.containing(
            NSPredicate(format: "value CONTAINS[c] %@", "type /login")).firstMatch
        XCTAssertTrue(instruction.waitForExistence(timeout: 5),
                      "the Overview must name the login command")
    }

    func testSignedInStackIsNotToldHowToSignIn() {
        let app = openOverview(fixture: "healthy")
        let instruction = app.staticTexts.containing(
            NSPredicate(format: "value CONTAINS[c] %@", "type /login")).firstMatch
        XCTAssertFalse(instruction.waitForExistence(timeout: 3),
                       "a signed-in stack must not be shown login instructions")
    }
}
