import XCTest
@testable import LLMUsage

final class AppLaunchTests: XCTestCase {
    func testProductIdentityIsStable() {
        XCTAssertEqual(AppIdentity.name, "LLM Usage")
        XCTAssertEqual(AppIdentity.bundleIdentifier, "com.biswajitbastia.LLMUsage")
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
