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
        app.launchArguments = ["-uiFixture", "onboardingClaude", "-showOnboarding"]
        app.launch()
        return app
    }

    private func launchOnboarding(fixture: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiFixture", fixture, "-showOnboarding"]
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

    func testEveryPageIsReachable() {
        let app = launchOnboarding()
        XCTAssertTrue(app.staticTexts["Private by design"].waitForExistence(timeout: 10))

        app.buttons["Continue"].click()
        XCTAssertTrue(app.staticTexts["Choose your AI providers"].waitForExistence(timeout: 5))

        app.buttons["Continue"].click()
        XCTAssertTrue(
            app.staticTexts["Warn me before it matters"].waitForExistence(timeout: 5))
    }

    /// The whole point: refusing notifications must still finish the flow.
    /// The flow now ends on the alerts page itself — there is no extra
    /// "You're all set" step to press through.
    func testDecliningAlertsStillFinishesTheFlow() {
        let app = launchOnboarding()
        XCTAssertTrue(app.staticTexts["Private by design"].waitForExistence(timeout: 10))
        app.buttons["Continue"].click()
        app.buttons["Continue"].click()

        XCTAssertTrue(app.buttons["Not now"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Open Dashboard"].exists)
        app.buttons["Not now"].click()

        XCTAssertTrue(app.statusItems.firstMatch.waitForExistence(timeout: 5))
    }

    func testProviderDetectionIsShownPerProvider() {
        let app = launchOnboarding()
        XCTAssertTrue(app.staticTexts["Private by design"].waitForExistence(timeout: 10))
        app.buttons["Continue"].click()

        for name in ["Claude", "Codex", "Grok", "Gemini"] {
            XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 5),
                          "\(name) missing from the detection page")
        }
        XCTAssertTrue(app.staticTexts["WE FOUND"].exists)
        XCTAssertTrue(app.staticTexts["OTHER PROVIDERS"].exists)
    }

    func testAProviderCanBeAddedAndRemovedDuringOnboarding() {
        let app = launchOnboarding()
        XCTAssertTrue(app.staticTexts["Private by design"].waitForExistence(timeout: 10))
        app.buttons["Continue"].click()

        let addCodex = app.buttons["Add Codex"]
        XCTAssertTrue(addCodex.waitForExistence(timeout: 5))
        addCodex.click()
        XCTAssertTrue(app.buttons["Remove Codex"].waitForExistence(timeout: 5))
    }

    func testNoDetectedProvidersStillOffersManualAdd() {
        let app = launchOnboarding(fixture: "noProviders")
        XCTAssertTrue(app.staticTexts["Private by design"].waitForExistence(timeout: 10))
        app.buttons["Continue"].click()

        XCTAssertTrue(app.staticTexts["OTHER PROVIDERS"].waitForExistence(timeout: 5))
        let addClaude = app.buttons["Add manually Claude"]
        XCTAssertTrue(addClaude.exists)
        addClaude.click()
        XCTAssertTrue(app.buttons["Remove Claude"].waitForExistence(timeout: 5))
    }

    func testDashboardCanOpenProviderManager() {
        let app = launchOnboarding()
        XCTAssertTrue(app.staticTexts["Private by design"].waitForExistence(timeout: 10))
        app.buttons["Continue"].click()
        app.buttons["Continue"].click()
        app.buttons["Open Dashboard"].click()

        let manage = app.buttons["Manage providers"]
        XCTAssertTrue(manage.waitForExistence(timeout: 5))
        manage.click()
        XCTAssertTrue(app.staticTexts["Manage AI providers"].waitForExistence(timeout: 5))
    }

    func testFinishingLeavesTheMenuBarItemInPlace() {
        let app = launchOnboarding()
        XCTAssertTrue(app.staticTexts["Private by design"].waitForExistence(timeout: 10))
        app.buttons["Continue"].click()
        app.buttons["Continue"].click()
        XCTAssertTrue(app.buttons["Open Dashboard"].waitForExistence(timeout: 5))
        app.buttons["Open Dashboard"].click()

        XCTAssertTrue(app.statusItems.firstMatch.waitForExistence(timeout: 5))
    }
}
