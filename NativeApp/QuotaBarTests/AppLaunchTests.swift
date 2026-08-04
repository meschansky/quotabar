import XCTest
@testable import QuotaBar

private actor DetectionCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}

private struct CredentialProbeProvider: UsageProvider {
    let id = ProviderID.claude
    let detections: DetectionCounter

    func detect() async -> ConnectionState {
        await detections.increment()
        return .connected
    }

    func fetchUsage(now: Date) async throws -> UsageSnapshot {
        throw ProviderError.needsLogin("fixture needs login")
    }
}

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

    @MainActor
    func testConnectionStateCacheStartsEmptyAndUsesInjectedProviders() async throws {
        let settings = SettingsStore(defaults: try XCTUnwrap(
            UserDefaults(suiteName: "connection-cache-\(UUID().uuidString)")))
        settings.replaceProviderSelection(
            enabled: Set(ProviderCatalog.usageSupportedIDs),
            primary: .claude)
        let environment = AppEnvironment(
            settings: settings,
            history: try HistoryStore(path: ":memory:"),
            providers: [
                FixtureProvider(id: .claude,
                                failure: .needsLogin("fixture needs login")),
                FixtureProvider(id: .codex,
                                failure: .notInstalled("fixture not installed")),
                FixtureProvider(id: .grok,
                                failure: .unavailable("fixture unavailable")),
                FixtureProvider(id: .gemini, percentages: [("~day", 12)],
                                approximate: true),
            ])

        XCTAssertTrue(environment.connectionStates.isEmpty,
                      "constructing/rendering must not trigger detection")
        await environment.coordinator.refresh()

        XCTAssertEqual(environment.connectionStates, [
            .claude: .needsLogin("fixture needs login"),
            .codex: .notInstalled,
            .grok: .unavailable("fixture unavailable"),
            .gemini: .connected,
        ])
    }

    @MainActor
    func testDiscoveryRefreshesItsOwnPublishedCacheWithoutCredentialDetection()
        async throws {
        let settings = SettingsStore(defaults: try XCTUnwrap(
            UserDefaults(suiteName: "connection-detect-\(UUID().uuidString)")))
        let detections = DetectionCounter()
        let discovery = ProviderDiscoveryService { entry in
            ProviderDiscoveryEvidence(executableFound: entry.id == .claude,
                                      configurationFound: entry.id == .claude)
        }
        let environment = AppEnvironment(
            settings: settings,
            history: try HistoryStore(path: ":memory:"),
            providers: [CredentialProbeProvider(detections: detections)],
            discoveryService: discovery)

        XCTAssertTrue(environment.discoveryStates.isEmpty)
        let returned = await environment.discoverProviders()

        XCTAssertEqual(returned[.claude], .installedAndReady)
        XCTAssertEqual(returned[.codex], .notInstalled)
        XCTAssertEqual(environment.discoveryStates, returned)
        let detectionCount = await detections.count
        XCTAssertEqual(detectionCount, 0,
                       "local discovery must never ask adapters for credentials")
    }

    @MainActor
    func testUsageRefreshDerivesConnectionStateWithoutRunningCredentialDetection()
        async throws {
        let detections = DetectionCounter()
        let settings = SettingsStore(defaults: try XCTUnwrap(
            UserDefaults(suiteName: "connection-refresh-\(UUID().uuidString)")))
        settings.replaceProviderSelection(enabled: [.claude], primary: .claude)
        let environment = AppEnvironment(
            settings: settings,
            history: try HistoryStore(path: ":memory:"),
            providers: [CredentialProbeProvider(detections: detections)])

        await environment.coordinator.refresh()
        await environment.coordinator.refresh()

        let detectionCount = await detections.count
        XCTAssertEqual(detectionCount, 0,
                       "refresh-time state caching must not invoke detect(), "
                       + "because Claude detection reads credentials")
        XCTAssertEqual(environment.connectionStates,
                       [.claude: .needsLogin("fixture needs login")])
    }

    func testProductFixturesKeepEveryIntendedProviderEnabled() {
        XCTAssertEqual(UIFixture.healthy.enabledProviderIDs,
                       Set(ProviderCatalog.usageSupportedIDs))
        XCTAssertEqual(UIFixture.plannerReady.enabledProviderIDs,
                       Set(ProviderCatalog.usageSupportedIDs))
        XCTAssertEqual(UIFixture.strongCancellation.enabledProviderIDs,
                       [.claude, .codex, .grok])
    }

    func testOnboardingFixturesRemainPurposeSpecific() {
        XCTAssertEqual(UIFixture.onboardingClaude.enabledProviderIDs, [.claude])
        XCTAssertEqual(UIFixture.noProviders.enabledProviderIDs, [])
        for fixture in UIFixture.allCases {
            XCTAssertTrue(fixture.enabledProviderIDs.allSatisfy(
                ProviderCatalog.isUsageSupported), fixture.rawValue)
        }
    }
}
