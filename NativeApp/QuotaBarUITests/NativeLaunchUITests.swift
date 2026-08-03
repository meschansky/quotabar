import XCTest

@MainActor
final class NativeLaunchUITests: XCTestCase {
    func testMenuBarApplicationLaunches() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertNotEqual(app.state, .notRunning)
    }
}
