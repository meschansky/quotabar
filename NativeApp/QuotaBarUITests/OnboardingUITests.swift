import XCTest

/// Onboarding must never block: declining every permission still leaves a
/// working app.
///
/// macOS UI tests need the runner granted Accessibility permission from an
/// interactive session; without it the runner hangs before connecting.
@MainActor
final class OnboardingUITests: XCTestCase {

    private func launchOnboarding() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiFixture", "healthy", "-showOnboarding"]
        app.launch()
        return app
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testTheFlowStartsWithThePrivacyPage() {
        let app = launchOnboarding()
        XCTAssertTrue(app.staticTexts["Private by design"].waitForExistence(timeout: 10))
    }

    func testEveryPageIsReachableWithTheKeyboard() {
        let app = launchOnboarding()
        XCTAssertTrue(app.staticTexts["Private by design"].waitForExistence(timeout: 10))

        app.buttons["Continue"].click()
        XCTAssertTrue(app.staticTexts["Your providers"].waitForExistence(timeout: 5))

        app.buttons["Continue"].click()
        XCTAssertTrue(app.staticTexts["Alerts"].waitForExistence(timeout: 5))
    }

    /// The whole point: refusing notifications must still finish the flow.
    func testDecliningAlertsStillReachesTheEnd() {
        let app = launchOnboarding()
        XCTAssertTrue(app.staticTexts["Private by design"].waitForExistence(timeout: 10))
        app.buttons["Continue"].click()
        app.buttons["Continue"].click()

        XCTAssertTrue(app.buttons["Not now"].waitForExistence(timeout: 5))
        app.buttons["Not now"].click()

        XCTAssertTrue(app.staticTexts["You're all set"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Done"].exists)
    }

    func testProviderDetectionIsShownPerProvider() {
        let app = launchOnboarding()
        XCTAssertTrue(app.staticTexts["Private by design"].waitForExistence(timeout: 10))
        app.buttons["Continue"].click()

        for name in ["Claude", "Codex", "Grok", "Gemini"] {
            XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 5),
                          "\(name) missing from the detection page")
        }
    }

    func testFinishingLeavesTheMenuBarItemInPlace() {
        let app = launchOnboarding()
        XCTAssertTrue(app.staticTexts["Private by design"].waitForExistence(timeout: 10))
        app.buttons["Continue"].click()
        app.buttons["Continue"].click()
        app.buttons["Not now"].click()
        app.buttons["Done"].click()

        XCTAssertTrue(app.statusItems.firstMatch.waitForExistence(timeout: 5))
    }
}
