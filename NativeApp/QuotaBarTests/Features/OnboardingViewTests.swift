import SwiftUI
import XCTest
@testable import QuotaBar

/// The first-run flow. Its one hard rule: declining every permission still
/// leaves a working app, so nothing here may become a dead end.
@MainActor
final class OnboardingViewTests: XCTestCase {

    // MARK: - Pages

    func testTheFlowIsThreePages() {
        XCTAssertEqual(OnboardingPage.allCases.count, 3)
        XCTAssertEqual(OnboardingPage.allCases.map(\.title),
                       ["Private by design", "Choose your AI providers",
                        "Warn me before it matters"])
    }

    /// The old fourth page said "You're all set" and then made you press Done.
    /// The last page now finishes the flow itself.
    func testTheLastPageOpensTheDashboardRatherThanAskingAgain() {
        XCTAssertEqual(OnboardingPage.privacy.advanceTitle, "Continue")
        XCTAssertEqual(OnboardingPage.providers.advanceTitle, "Continue")
        XCTAssertEqual(OnboardingPage.alerts.advanceTitle, "Open Dashboard")
        XCTAssertTrue(OnboardingPage.alerts.isLast)
        XCTAssertFalse(OnboardingPage.privacy.isLast)
    }

    func testThereIsNothingToGoBackToOnTheFirstPage() {
        XCTAssertFalse(OnboardingPage.privacy.showsBack)
        XCTAssertTrue(OnboardingPage.providers.showsBack)
        XCTAssertTrue(OnboardingPage.alerts.showsBack)
    }

    // MARK: - Rendering

    private func rendered(_ page: OnboardingPage,
                          states: [ProviderID: ProviderDiscoveryState] = [:])
        -> CGImage? {
        ImageRenderer(content:
            OnboardingView(discoveryStates: states,
                           enabledProviders: [.claude],
                           primaryProvider: .claude,
                           initialPage: page)
                .environment(\.colorScheme, .dark)).cgImage
    }

    func testEveryPageRenders() {
        let states: [ProviderID: ProviderDiscoveryState] = [
            .claude: .installedAndReady, .codex: .installedAndReady,
            .grok: .installedAndReady,
            .gemini: .installedNeedsSetup("sign in"),
        ]
        for page in OnboardingPage.allCases {
            XCTAssertNotNil(rendered(page, states: states),
                            "\(page) failed to lay out")
        }
    }

    /// Detection has not finished on first paint, and the page must still be
    /// readable rather than empty.
    func testTheDetectionPageRendersBeforeDetectionFinishes() {
        XCTAssertNotNil(rendered(.providers))
    }

    // MARK: - Callbacks

    func testEveryExitFromTheFlowIsWiredUp() {
        var providerChanges: [(ProviderID, Bool)] = []
        var primary: ProviderID?, checks = 0
        var enabled = 0, skipped = 0, opened = 0, finished = 0
        let view = OnboardingView(
                                  onSetProviderEnabled: {
                                      providerChanges.append(($0, $1))
                                  },
                                  onSetPrimaryProvider: { primary = $0 },
                                  onCheckAgain: { checks += 1 },
                                  onEnableAlerts: { enabled += 1 },
                                  onSkipAlerts: { skipped += 1 },
                                  onOpenDashboard: { opened += 1 },
                                  onFinish: { finished += 1 })
        view.onSetProviderEnabled(.codex, true)
        view.onSetPrimaryProvider(.codex)
        view.onCheckAgain()
        view.onEnableAlerts()
        view.onSkipAlerts()
        view.onOpenDashboard()
        view.onFinish()
        XCTAssertEqual([enabled, skipped, opened, finished], [1, 1, 1, 1])
        XCTAssertEqual(providerChanges.map(\.0), [.codex])
        XCTAssertEqual(providerChanges.map(\.1), [true])
        XCTAssertEqual(primary, .codex)
        XCTAssertEqual(checks, 1)
    }
}
