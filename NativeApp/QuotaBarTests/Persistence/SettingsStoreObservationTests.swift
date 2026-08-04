import Combine
import XCTest
@testable import QuotaBar

final class SettingsStoreObservationTests: XCTestCase {

    func testChangingAlertThresholdPublishesImmediately() throws {
        let suiteName = "SettingsStoreObservationTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsStore(defaults: defaults)
        let changed = expectation(description: "alert threshold changed")
        var cancellable: AnyCancellable? = settings.objectWillChange.sink {
            changed.fulfill()
        }

        settings.alertThreshold = 75

        wait(for: [changed], timeout: 0.1)
        XCTAssertEqual(settings.alertThreshold, 75)
        withExtendedLifetime(cancellable) {}
        cancellable = nil
    }

    func testContinuityTogglesPublishObjectWillChange() throws {
        let suiteName = "SettingsStoreObservationTests-continuity-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsStore(defaults: defaults)
        let changed = expectation(description: "continuity toggles changed")
        changed.expectedFulfillmentCount = 2
        var cancellable: AnyCancellable? = settings.objectWillChange.sink {
            changed.fulfill()
        }

        settings.continuityEnabled = true
        settings.continuityAlertsEnabled = false

        wait(for: [changed], timeout: 0.1)
        withExtendedLifetime(cancellable) {}
        cancellable = nil
    }
}
