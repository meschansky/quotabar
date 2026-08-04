import XCTest
@testable import QuotaBar

final class ProviderDiscoveryServiceTests: XCTestCase {

    func testDiscoveryStateLabelsCoverEveryHonestOutcome() {
        let cases: [(ProviderDiscoveryState, String)] = [
            (.detecting, "Checking"),
            (.installedAndReady, "Ready"),
            (.installedNeedsSetup("Sign in"), "Needs login"),
            (.notInstalled, "Not installed"),
            (.unavailable("Unreadable"), "Unavailable"),
            (.usageIntegrationUnsupported, "Unsupported"),
        ]
        for (state, label) in cases {
            XCTAssertEqual(state.statusLabel, label)
        }
    }

    func testDiscoveryClassifiesReadySetupMissingAndUnsupportedProviders() async {
        let service = ProviderDiscoveryService { entry in
            switch entry.id {
            case .claude:
                ProviderDiscoveryEvidence(executableFound: true,
                                          configurationFound: true)
            case .codex:
                ProviderDiscoveryEvidence(executableFound: true,
                                          configurationFound: false)
            case .kimi:
                ProviderDiscoveryEvidence(executableFound: true,
                                          configurationFound: true)
            default:
                ProviderDiscoveryEvidence(executableFound: false,
                                          configurationFound: false)
            }
        }

        let states = await service.discover()

        XCTAssertEqual(states[.claude], .installedAndReady)
        guard case .installedNeedsSetup = states[.codex] else {
            return XCTFail("Codex should need setup when only its executable exists")
        }
        XCTAssertEqual(states[.kimi], .usageIntegrationUnsupported)
        XCTAssertEqual(states[.gemini], .notInstalled)
    }

    func testOneProbeFailureDoesNotBlockOtherProviders() async {
        let service = ProviderDiscoveryService { entry in
            if entry.id == .codex { throw ProbeFailure.broken }
            return ProviderDiscoveryEvidence(executableFound: entry.id == .claude,
                                             configurationFound: entry.id == .claude)
        }

        let states = await service.discover()

        XCTAssertEqual(states[.claude], .installedAndReady)
        guard case .unavailable = states[.codex] else {
            return XCTFail("Codex failure should be isolated as unavailable")
        }
        XCTAssertEqual(states.count, ProviderCatalog.entries.count)
    }

    func testCachedDiscoveryOnlyProbesAgainWhenForced() async {
        let calls = DiscoveryCallCounter()
        let service = ProviderDiscoveryService { _ in
            await calls.increment()
            return ProviderDiscoveryEvidence(executableFound: false,
                                             configurationFound: false)
        }

        _ = await service.discover()
        _ = await service.discover()
        let cachedCalls = await calls.value
        XCTAssertEqual(cachedCalls, ProviderCatalog.entries.count)

        _ = await service.discover(force: true)
        let forcedCalls = await calls.value
        XCTAssertEqual(forcedCalls, ProviderCatalog.entries.count * 2)
    }

    func testReadyProvidersExcludeUnsupportedIntegrations() async {
        let service = ProviderDiscoveryService { _ in
            ProviderDiscoveryEvidence(executableFound: true,
                                      configurationFound: true)
        }
        let states = await service.discover()

        XCTAssertEqual(ProviderDiscoveryService.readyProviders(in: states),
                       Set(ProviderCatalog.usageSupportedIDs))
    }

    private enum ProbeFailure: Error { case broken }
}

private actor DiscoveryCallCounter {
    private var calls = 0
    var value: Int { calls }
    func increment() { calls += 1 }
}
