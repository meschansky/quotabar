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

    func testContinuityDefaultsAndRoundTrips() throws {
        let (settings, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertFalse(settings.continuityEnabled)
        XCTAssertTrue(settings.continuityAlertsEnabled)
        XCTAssertEqual(settings.continuityAlertMemory, ContinuityAlertMemory())

        settings.continuityEnabled = true
        settings.continuityAlertsEnabled = false
        settings.continuityAlertMemory = ContinuityAlertMemory(
            lastSuggestionID: ContinuityFingerprint.make(["s", "codex"]),
            lastDeliveredAt: Date(timeIntervalSince1970: 1_785_840_000))

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertTrue(reloaded.continuityEnabled)
        XCTAssertFalse(reloaded.continuityAlertsEnabled)
        XCTAssertEqual(reloaded.continuityAlertMemory.lastSuggestionID?.count, 64)
        XCTAssertEqual(
            reloaded.continuityAlertMemory.lastDeliveredAt?.timeIntervalSince1970,
            1_785_840_000)

        // Memory must never encode plaintext transcript/project content —
        // only the opaque fingerprint fields above.
        let raw = try XCTUnwrap(defaults.data(forKey: "continuityAlertMemory"))
        let asString = String(decoding: raw, as: UTF8.self)
        XCTAssertFalse(asString.contains("Finish the parser"))
        XCTAssertFalse(asString.contains("/tmp/"))
        XCTAssertFalse(asString.contains("claude-fixture"))
    }

    func testActivityBreakdownConsentDefaultsOffAndRoundTripsAlone() throws {
        let (settings, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertFalse(settings.activityBreakdownEnabled)

        settings.activityBreakdownEnabled = true

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertTrue(reloaded.activityBreakdownEnabled)
        XCTAssertFalse(reloaded.sessionEvidenceEnabled,
                       "activity consent must not imply Context evidence consent")
        XCTAssertFalse(reloaded.continuityEnabled,
                       "activity consent must not imply Continuity consent")

        // The consent is a bare flag: no transcript, path, or category value
        // may ride along with it.
        XCTAssertEqual(defaults.object(forKey: "activityBreakdownEnabled") as? Bool,
                       true)
    }

    func testLegacyDefaultsCompatibilityForContinuity() throws {
        let suiteName = "SettingsStoreTests-legacy-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        // No keys written — getters must match product defaults.
        let settings = SettingsStore(defaults: defaults)
        XCTAssertFalse(settings.continuityEnabled)
        XCTAssertTrue(settings.continuityAlertsEnabled)
        XCTAssertNil(settings.continuityAlertMemory.lastSuggestionID)
        XCTAssertNil(settings.continuityAlertMemory.lastDeliveredAt)
    }
}
