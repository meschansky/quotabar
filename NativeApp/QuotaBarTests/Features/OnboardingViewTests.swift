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
                       ["Private by design", "Found on this Mac",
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

    // MARK: - Detection chips

    func testTheDetectionChipIsShortEnoughForAChip() {
        XCTAssertEqual(
            ProviderConnectionLabel.shortText(.claude, state: .connected),
            "Connected")
        XCTAssertEqual(
            ProviderConnectionLabel.shortText(.gemini, state: .needsLogin("x")),
            "Needs login")
        XCTAssertEqual(ProviderConnectionLabel.shortText(.codex, state: nil),
                       "Checking…")
    }

    // MARK: - Rendering

    private func rendered(_ page: OnboardingPage,
                          states: [ProviderID: ConnectionState] = [:])
        -> CGImage? {
        ImageRenderer(content:
            OnboardingView(providerStates: states, initialPage: page)
                .environment(\.colorScheme, .dark)).cgImage
    }

    func testEveryPageRenders() {
        let states: [ProviderID: ConnectionState] = [
            .claude: .connected, .codex: .connected, .grok: .connected,
            .gemini: .needsLogin("sign in"),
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
        var enabled = 0, skipped = 0, opened = 0, finished = 0
        let view = OnboardingView(onEnableAlerts: { enabled += 1 },
                                  onSkipAlerts: { skipped += 1 },
                                  onOpenDashboard: { opened += 1 },
                                  onFinish: { finished += 1 })
        view.onEnableAlerts()
        view.onSkipAlerts()
        view.onOpenDashboard()
        view.onFinish()
        XCTAssertEqual([enabled, skipped, opened, finished], [1, 1, 1, 1])
    }
}
