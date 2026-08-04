import Combine
import XCTest
@testable import QuotaBar

final class SettingsStoreTests: XCTestCase {

    private func isolatedStore() throws -> (SettingsStore, UserDefaults, String) {
        let suiteName = "SettingsStoreTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        return (SettingsStore(defaults: defaults), defaults, suiteName)
    }

    func testEveryMenuBarDisplayModeRoundTrips() throws {
        let (settings, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(settings.menuBarDisplayMode, .iconAndPercent)
        for mode in MenuBarDisplayMode.allCases {
            settings.menuBarDisplayMode = mode
            XCTAssertEqual(SettingsStore(defaults: defaults).menuBarDisplayMode, mode)
        }
    }

    func testForecastAlertsDefaultOnAndRoundTrip() throws {
        let (settings, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertTrue(settings.forecastAlertsEnabled)
        settings.forecastAlertsEnabled = false
        XCTAssertFalse(SettingsStore(defaults: defaults).forecastAlertsEnabled)
        settings.forecastAlertsEnabled = true
        XCTAssertTrue(SettingsStore(defaults: defaults).forecastAlertsEnabled)
    }

    func testProviderAlertsDefaultOnAndPersistInIsolation() throws {
        let (settings, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        for provider in ProviderID.allCases {
            XCTAssertTrue(settings.alertsEnabled(for: provider), provider.displayName)
        }

        settings.setAlertsEnabled(false, for: .claude)
        let disabled = SettingsStore(defaults: defaults)
        XCTAssertFalse(disabled.alertsEnabled(for: .claude))
        XCTAssertTrue(disabled.alertsEnabled(for: .codex))
        XCTAssertTrue(disabled.alertsEnabled(for: .grok))
        XCTAssertTrue(disabled.alertsEnabled(for: .gemini))

        disabled.setAlertsEnabled(true, for: .claude)
        let reenabled = SettingsStore(defaults: defaults)
        for provider in ProviderID.allCases {
            XCTAssertTrue(reenabled.alertsEnabled(for: provider), provider.displayName)
        }
    }

    func testNewMutablePreferencesPublishImmediately() throws {
        let (settings, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let changed = expectation(description: "new settings changed")
        changed.expectedFulfillmentCount = 3
        var cancellable: AnyCancellable? = settings.objectWillChange.sink {
            changed.fulfill()
        }

        settings.menuBarDisplayMode = .icon
        settings.forecastAlertsEnabled = false
        settings.setAlertsEnabled(false, for: .claude)

        wait(for: [changed], timeout: 0.1)
        withExtendedLifetime(cancellable) {}
        cancellable = nil
    }

    func testAlertRecordDecodesOldJSONWithResetNotificationOff() throws {
        let oldJSON = Data("""
        {"state":"UNSAFE","notifiedUnsafe":true,"notifiedThreshold":false}
        """.utf8)

        let decoded = try JSONDecoder.llmUsage.decode(AlertRecord.self, from: oldJSON)

        XCTAssertEqual(decoded.state, .unsafe)
        XCTAssertTrue(decoded.notifiedUnsafe)
        XCTAssertFalse(decoded.notifiedThreshold)
        XCTAssertFalse(decoded.notifiedReset)
    }

    func testAlertRecordRoundTripsResetNotificationOn() throws {
        let record = AlertRecord(state: .safe, notifiedUnsafe: false,
                                 notifiedThreshold: true, notifiedReset: true)

        let data = try JSONEncoder.llmUsage.encode(record)
        let decoded = try JSONDecoder.llmUsage.decode(AlertRecord.self, from: data)

        XCTAssertEqual(decoded, record)
        XCTAssertTrue(decoded.notifiedReset)
    }
}
