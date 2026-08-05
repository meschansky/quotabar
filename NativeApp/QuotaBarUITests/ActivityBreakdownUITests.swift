import XCTest

/// Drives the synthetic Activity fixture end to end: the card exists on the
/// provider page, below History, and its window selection is reachable.
@MainActor
final class ActivityBreakdownUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Reached through onboarding rather than the status item: a full menu bar
    /// can leave the status item unhittable, which says nothing about the card.
    private func openClaudePage() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiFixture", "activityBreakdown", "-showOnboarding"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Private by design"]
            .waitForExistence(timeout: 20))
        app.buttons["Continue"].click()
        XCTAssertTrue(app.staticTexts["Choose your AI providers"]
            .waitForExistence(timeout: 20))
        app.buttons["Continue"].click()
        let open = app.buttons["Open Dashboard"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.click()

        // The rail row announces its reading too ("Claude, 10% used"), so an
        // exact-label lookup would never match.
        let claude = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Claude")).firstMatch
        XCTAssertTrue(claude.waitForExistence(timeout: 20))
        claude.click()
        return app
    }

    func testTheCardSitsBelowHistoryAndAddsUpToTheProviderTotal() {
        let app = openClaudePage()

        let history = app.staticTexts["History"].firstMatch
        let card = app.staticTexts["Activity breakdown"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(card.frame.minY, history.frame.minY,
                             "Activity breakdown must sit below History")

        XCTAssertTrue(app.staticTexts["10.0% used"].firstMatch.exists)
        for row in ["Build & edit", "Debug & test", "Plan & design",
                    "Review & explain", "Research & explore", "Unclassified"] {
            XCTAssertTrue(app.staticTexts[row].firstMatch.exists,
                          "\(row) row missing")
        }
        // The approved mockup: 4.2 + 2.3 + 1.5 + 0.9 + 0.6 + 0.5 = 10.0.
        for value in ["4.2%", "2.3%", "1.5%", "0.9%", "0.6%", "0.5%"] {
            XCTAssertTrue(app.staticTexts[value].firstMatch.exists,
                          "\(value) missing from the breakdown")
        }
    }

    func testTheWindowSelectionIsReachableAndAnnouncesItself() {
        let app = openClaudePage()

        let weekly = app.buttons["Activity window: Current weekly window"].firstMatch
        XCTAssertTrue(weekly.waitForExistence(timeout: 10))
        XCTAssertTrue(weekly.isHittable)
        weekly.click()

        XCTAssertTrue(app.staticTexts["40.0% used"].firstMatch
            .waitForExistence(timeout: 5),
            "selecting the weekly window must switch the attributed total")
    }
}
