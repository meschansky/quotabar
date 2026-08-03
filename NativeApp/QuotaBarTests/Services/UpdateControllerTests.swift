import XCTest
@testable import QuotaBar

@MainActor
private final class FakeUpdateChecker: UpdateChecking {
    var canCheckForUpdates = true
    var automaticallyChecksForUpdates = false
    private(set) var checkCount = 0

    func checkForUpdates() { checkCount += 1 }
}

@MainActor
final class UpdateControllerTests: XCTestCase {

    private var settings: SettingsStore!
    private var suiteName: String!

    override func setUp() async throws {
        suiteName = "updates-\(UUID().uuidString)"
        settings = SettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
    }

    override func tearDown() async throws {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    func testCheckingInvokesTheUpdaterExactlyOnce() {
        let checker = FakeUpdateChecker()
        let controller = UpdateController(checker: checker, settings: settings)

        controller.checkForUpdates()
        XCTAssertEqual(checker.checkCount, 1)
    }

    func testTheButtonIsRestoredAfterACheck() {
        let controller = UpdateController(checker: FakeUpdateChecker(),
                                          settings: settings)
        XCTAssertFalse(controller.isChecking)
        controller.checkForUpdates()
        XCTAssertFalse(controller.isChecking, "the button must not stay disabled")
        XCTAssertTrue(controller.isAvailable)
    }

    func testAnUnavailableUpdaterIsReportedRatherThanCrashing() {
        let checker = FakeUpdateChecker()
        checker.canCheckForUpdates = false
        let controller = UpdateController(checker: checker, settings: settings)

        XCTAssertFalse(controller.isAvailable)
        controller.checkForUpdates()
        XCTAssertEqual(checker.checkCount, 0, "an unusable updater is not invoked")
    }

    /// A Debug build has no feed at all; the app must still work.
    func testNoUpdaterAtAllIsHarmless() {
        let controller = UpdateController(checker: nil, settings: settings)
        XCTAssertFalse(controller.isAvailable)
        controller.checkForUpdates()
        XCTAssertFalse(controller.isChecking)
        controller.setAutomaticUpdates(true)
        XCTAssertTrue(settings.automaticUpdates)
    }

    func testTheStoredPreferenceIsAppliedToTheUpdater() {
        settings.automaticUpdates = false
        let checker = FakeUpdateChecker()
        checker.automaticallyChecksForUpdates = true

        _ = UpdateController(checker: checker, settings: settings)
        XCTAssertFalse(checker.automaticallyChecksForUpdates,
                       "the user's choice wins over the updater's default")
    }

    func testTogglingAutomaticUpdatesReachesBothStoreAndUpdater() {
        let checker = FakeUpdateChecker()
        let controller = UpdateController(checker: checker, settings: settings)

        controller.setAutomaticUpdates(true)
        XCTAssertTrue(settings.automaticUpdates)
        XCTAssertTrue(checker.automaticallyChecksForUpdates)

        controller.setAutomaticUpdates(false)
        XCTAssertFalse(settings.automaticUpdates)
        XCTAssertFalse(checker.automaticallyChecksForUpdates)
    }

    /// Sparkle must refuse to start without a real feed and a real public key,
    /// so an unsigned or misconfigured build can never self-update.
    func testSparkleRefusesToStartWithoutAFeedAndKey() {
        XCTAssertNil(SparkleUpdateChecker(bundle: Bundle(for: type(of: self))),
                     "the test bundle has no feed configured")
    }
}
