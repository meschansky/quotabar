import XCTest

/// The provider sheet has no title bar, so the Done button is the only visible
/// way out of it. A user reported being stuck there, which is what this covers.
@MainActor
final class ProviderSheetUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testProviderSheetOffersAWayOut() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiFixture", "healthy"]
        app.launch()

        let item = app.statusItems.firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10))

        item.click()
        let dashboard = app.buttons["Open dashboard"]
        XCTAssertTrue(dashboard.waitForExistence(timeout: 5))
        dashboard.click()

        let manage = app.buttons["Manage providers"]
        XCTAssertTrue(manage.waitForExistence(timeout: 10))
        manage.click()

        let done = app.buttons["Done managing providers"]
        XCTAssertTrue(done.waitForExistence(timeout: 5),
                      "the provider sheet must show a Done button")
        XCTAssertTrue(done.isHittable,
                      "the Done button must be on screen, not clipped")

        // The sheet used to grow to whatever the provider list needed, which
        // pushed Done off a small screen entirely.
        let sheet = app.sheets.firstMatch
        if sheet.exists {
            XCTAssertLessThanOrEqual(sheet.frame.height, 620,
                                     "the sheet must stay a fixed size, not "
                                         + "grow with the provider list")
        }

        done.click()
        XCTAssertFalse(done.waitForExistence(timeout: 3),
                       "Done must dismiss the sheet")
    }
}
