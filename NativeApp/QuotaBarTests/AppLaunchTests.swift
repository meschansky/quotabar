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

    /// Sparkle reads its feed and signing key straight from the Info.plist.
    /// Xcode's `INFOPLIST_KEY_*` settings silently drop keys it does not know,
    /// which once left these absent and the updater permanently inert.
    func testSparkleKeysReachTheInfoPlist() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        let feed = try XCTUnwrap(info["SUFeedURL"] as? String,
                                 "SUFeedURL missing — the updater would never start")
        XCTAssertTrue(feed.hasSuffix("/appcast.xml"), feed)
        XCTAssertNotNil(info["SUPublicEDKey"] as? String,
                        "SUPublicEDKey missing — updates could not be verified")
    }
}
