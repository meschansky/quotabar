import Combine
import XCTest
@testable import QuotaBar

final class ProviderCatalogTests: XCTestCase {

    func testCatalogSeparatesQuotaIntegrationsFromInformationalProviders() throws {
        XCTAssertEqual(ProviderCatalog.entries.map(\.id),
                       [.claude, .codex, .grok, .gemini, .opendesign,
                        .kimi, .kiro, .qwen, .copilot])
        XCTAssertEqual(ProviderCatalog.usageSupportedIDs,
                       [.claude, .codex, .grok, .gemini, .opendesign])

        for provider in [ProviderID.kimi, .kiro, .qwen, .copilot] {
            let entry = try XCTUnwrap(ProviderCatalog.entry(for: provider))
            XCTAssertEqual(entry.supportStatus, .usageUnsupported)
            XCTAssertFalse(entry.supportsAuthoritativeQuota)
            XCTAssertNil(entry.usageSource)
        }
    }

    func testCatalogCarriesSafeDetectionAndRecoveryMetadata() {
        for entry in ProviderCatalog.entries {
            XCTAssertFalse(entry.displayName.isEmpty)
            XCTAssertFalse(entry.executableNames.isEmpty)
            XCTAssertFalse(entry.detectionHints.isEmpty)
            XCTAssertFalse(entry.setupInstructions.isEmpty)
            XCTAssertNotNil(entry.documentationURL.scheme)
        }
    }

    @MainActor
    func testLiveAdapterRegistryExactlyMatchesUsageSupportedCatalog() throws {
        let suite = "ProviderAdapterRegistryTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)

        XCTAssertEqual(ProviderAdapterRegistry.makeProviders(settings: settings)
            .map(\.id), ProviderCatalog.usageSupportedIDs)
        for provider in [ProviderID.kimi, .kiro, .qwen, .copilot] {
            XCTAssertNil(ProviderAdapterRegistry.makeProvider(
                provider, settings: settings))
        }
    }
}

final class ProviderSelectionSettingsTests: XCTestCase {

    private func isolatedStore() throws -> (SettingsStore, UserDefaults, String) {
        let suiteName = "ProviderSelectionSettingsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        return (SettingsStore(defaults: defaults), defaults, suiteName)
    }

    func testFreshSelectionStartsEmptyAndUninitialized() throws {
        let (settings, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertFalse(settings.hasInitializedProviderSelection)
        XCTAssertEqual(settings.enabledProviderIDs, [])
        XCTAssertNil(settings.primaryProviderID)
    }

    func testFirstRunPrefersReadyClaudeAndOtherwiseUsesCatalogOrder() throws {
        let (settings, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        settings.initializeProviderSelection(readyProviders: [.gemini, .claude])
        XCTAssertEqual(settings.enabledProviderIDs, [.claude])
        XCTAssertEqual(settings.primaryProviderID, .claude)

        let secondSuite = "ProviderSelectionSettingsTests-\(UUID().uuidString)"
        let secondDefaults = try XCTUnwrap(UserDefaults(suiteName: secondSuite))
        defer { secondDefaults.removePersistentDomain(forName: secondSuite) }
        let fallback = SettingsStore(defaults: secondDefaults)

        fallback.initializeProviderSelection(readyProviders: [.gemini, .grok])
        XCTAssertEqual(fallback.enabledProviderIDs, [.grok])
        XCTAssertEqual(fallback.primaryProviderID, .grok)
    }

    func testNoReadyProviderInitializesAnHonestEmptySelection() throws {
        let (settings, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        settings.initializeProviderSelection(readyProviders: [])

        XCTAssertTrue(settings.hasInitializedProviderSelection)
        XCTAssertEqual(settings.enabledProviderIDs, [])
        XCTAssertNil(settings.primaryProviderID)
    }

    func testEnabledAndPrimaryProvidersRoundTripAndPublish() throws {
        let (settings, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let changed = expectation(description: "selection publishes")
        changed.expectedFulfillmentCount = 3
        var cancellable: AnyCancellable? = settings.objectWillChange.sink {
            changed.fulfill()
        }

        settings.setProviderEnabled(.claude, enabled: true)
        settings.setProviderEnabled(.codex, enabled: true)
        settings.setPrimaryProvider(.codex)

        wait(for: [changed], timeout: 0.1)
        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.enabledProviderIDs, [.claude, .codex])
        XCTAssertEqual(restored.primaryProviderID, .codex)
        withExtendedLifetime(cancellable) {}
        cancellable = nil
    }

    func testRemovingPrimaryChoosesNextEnabledAndFinalRemovalClearsIt() throws {
        let (settings, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        settings.replaceProviderSelection(enabled: [.gemini, .claude, .codex],
                                          primary: .codex)

        settings.setProviderEnabled(.codex, enabled: false)
        XCTAssertEqual(settings.enabledProviderIDs, [.claude, .gemini])
        XCTAssertEqual(settings.primaryProviderID, .claude)

        settings.setProviderEnabled(.claude, enabled: false)
        settings.setProviderEnabled(.gemini, enabled: false)
        XCTAssertEqual(settings.enabledProviderIDs, [])
        XCTAssertNil(settings.primaryProviderID)
    }

    func testUnsupportedProviderCannotBeEnabledOrMadePrimary() throws {
        let (settings, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        settings.setProviderEnabled(.kimi, enabled: true)
        settings.setPrimaryProvider(.kimi)

        XCTAssertEqual(settings.enabledProviderIDs, [])
        XCTAssertNil(settings.primaryProviderID)
    }

    func testExistingUserMigrationPreservesAllPreviouslyActiveProviders() throws {
        let (settings, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        settings.migrateProviderSelectionIfNeeded(isExistingUser: true,
                                                  retainedProviders: [.claude])

        XCTAssertTrue(settings.hasInitializedProviderSelection)
        XCTAssertEqual(settings.enabledProviderIDs,
                       [.claude, .codex, .grok, .gemini])
        XCTAssertEqual(settings.primaryProviderID, .claude)
    }

    func testMigrationDoesNotInitializeAFirstRunBeforeDiscovery() throws {
        let (settings, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        settings.migrateProviderSelectionIfNeeded(isExistingUser: false,
                                                  retainedProviders: [.claude])

        XCTAssertFalse(settings.hasInitializedProviderSelection)
        XCTAssertEqual(settings.enabledProviderIDs, [])
    }

    func testDisableAndReenablePreservePlanAndAlertPreferences() throws {
        let (settings, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        settings.replaceProviderSelection(enabled: [.claude, .codex],
                                          primary: .claude)
        settings.plans[.codex] = SubscriptionPlan(
            name: "Plus", monthlyCost: 20, currency: "USD")
        settings.setAlertsEnabled(false, for: .codex)

        settings.setProviderEnabled(.codex, enabled: false)
        settings.setProviderEnabled(.codex, enabled: true)

        XCTAssertEqual(settings.plans[.codex]?.name, "Plus")
        XCTAssertEqual(settings.plans[.codex]?.monthlyCost, 20)
        XCTAssertFalse(settings.alertsEnabled(for: .codex))
    }
}
