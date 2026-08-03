import XCTest
@testable import QuotaBar

final class AppLaunchTests: XCTestCase {
    func testProductIdentityIsStable() {
        XCTAssertEqual(AppIdentity.name, "QuotaBar")
        XCTAssertEqual(AppIdentity.bundleIdentifier, "app.quotabar.QuotaBar")
        XCTAssertEqual(AppIdentity.minimumSystemVersion, "13.0")
    }

    // Unit tests are hosted by the app, so Bundle.main is the built product:
    // this catches project.yml drifting away from the declared identity.
    func testBuiltProductMatchesDeclaredIdentity() {
        let info = Bundle.main.infoDictionary
        XCTAssertEqual(Bundle.main.bundleIdentifier, AppIdentity.bundleIdentifier)
        XCTAssertEqual(info?["CFBundleDisplayName"] as? String, AppIdentity.name)
        XCTAssertEqual(
            info?["LSMinimumSystemVersion"] as? String,
            AppIdentity.minimumSystemVersion
        )
        XCTAssertEqual(info?["LSUIElement"] as? Bool, true)
    }
}
