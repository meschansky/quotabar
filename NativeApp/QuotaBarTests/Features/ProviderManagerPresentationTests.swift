import SwiftUI
import XCTest
@testable import QuotaBar

final class ProviderManagerPresentationTests: XCTestCase {
    func testDetectedProvidersAreSeparatedFromTheRestInCatalogOrder() {
        let presentation = ProviderManagerPresentation(
            discoveryStates: [
                .claude: .installedAndReady,
                .kimi: .usageIntegrationUnsupported,
            ],
            enabledProviders: [.claude],
            primaryProvider: .claude)

        XCTAssertEqual(presentation.foundRows.map(\.id), [.claude, .kimi])
        XCTAssertEqual(presentation.otherRows.map(\.id),
                       [.codex, .grok, .gemini, .opendesign, .kiro, .qwen, .copilot])
        XCTAssertTrue(presentation.foundRows[0].isEnabled)
        XCTAssertTrue(presentation.foundRows[0].isPrimary)
        XCTAssertTrue(presentation.foundRows[0].isRecommended)
    }

    func testUnsupportedProvidersExplainWhyTheyCannotBeEnabled() throws {
        let presentation = ProviderManagerPresentation(
            discoveryStates: [.copilot: .usageIntegrationUnsupported],
            enabledProviders: [], primaryProvider: nil)
        let row = try XCTUnwrap(presentation.row(for: .copilot))

        XCTAssertFalse(row.canEnable)
        // "Unsupported" read as a verdict on the provider; this is a gap in
        // QuotaBar, and the detail line already says why.
        XCTAssertEqual(row.statusText, "Coming soon")
        XCTAssertTrue(row.detailText.contains("No stable usage source"))
    }

    func testNotInstalledSupportedProviderCanBeAddedManually() throws {
        let presentation = ProviderManagerPresentation(
            discoveryStates: [.codex: .notInstalled],
            enabledProviders: [], primaryProvider: nil)
        let row = try XCTUnwrap(presentation.row(for: .codex))

        XCTAssertTrue(row.canEnable)
        XCTAssertEqual(row.statusText, "Not installed")
        XCTAssertEqual(row.actionTitle, "Add manually")
    }

    func testSearchMatchesProviderNameAndDescriptionAndPreservesSections() {
        let byName = ProviderManagerPresentation(
            discoveryStates: [.qwen: .usageIntegrationUnsupported],
            enabledProviders: [], primaryProvider: nil, query: "qwen")
        XCTAssertEqual(byName.foundRows.map(\.id), [.qwen])
        XCTAssertTrue(byName.otherRows.isEmpty)

        let byDescription = ProviderManagerPresentation(
            discoveryStates: [:], enabledProviders: [], primaryProvider: nil,
            query: "github")
        XCTAssertEqual(byDescription.otherRows.map(\.id), [.copilot])
    }

    func testDetectingAndFailedChecksHaveHonestStatusCopy() throws {
        let detecting = ProviderManagerPresentation(
            discoveryStates: [.claude: .detecting],
            enabledProviders: [], primaryProvider: nil)
        XCTAssertEqual(try XCTUnwrap(detecting.row(for: .claude)).statusText,
                       "Checking this Mac…")

        let failed = ProviderManagerPresentation(
            discoveryStates: [.claude: .unavailable("Local check failed")],
            enabledProviders: [], primaryProvider: nil)
        XCTAssertEqual(try XCTUnwrap(failed.row(for: .claude)).statusText,
                       "Unavailable")
    }

    @MainActor
    func testManagerRendersDetectedEmptyAndMixedStates() {
        let scenarios: [[ProviderID: ProviderDiscoveryState]] = [
            [:],
            [.claude: .installedAndReady],
            [.claude: .installedAndReady, .codex: .installedNeedsSetup("Sign in"),
             .kimi: .usageIntegrationUnsupported],
        ]
        for states in scenarios {
            let image = ImageRenderer(content:
                ProviderManagerView(discoveryStates: states,
                                    enabledProviders: [.claude],
                                    primaryProvider: .claude)
                    .frame(width: 580, height: 560)
                    .environment(\.colorScheme, .dark)).cgImage
            XCTAssertNotNil(image)
        }
    }

    /// A macOS sheet draws no title bar, so the picker owns its only exit.
    /// Without this the dashboard sheet trapped the user.
    @MainActor
    func testTheSheetCarriesItsOwnDismissal() {
        var dismissals = 0
        let sheet = ProviderManagerView(discoveryStates: [:],
                                        enabledProviders: [.claude],
                                        primaryProvider: .claude,
                                        onDone: { dismissals += 1 })
        let done = try? XCTUnwrap(sheet.onDone)
        done?()
        XCTAssertEqual(dismissals, 1)
        XCTAssertNotNil(ImageRenderer(content:
            sheet.frame(width: 580, height: 560)
                .environment(\.colorScheme, .dark)).cgImage)
    }

    /// Onboarding embeds the same picker inline behind its own Continue/Back,
    /// so a second dismissal there would be a dead end.
    @MainActor
    func testTheOnboardingCopyHasNoDismissal() {
        XCTAssertNil(ProviderManagerView(discoveryStates: [:],
                                         enabledProviders: [.claude],
                                         primaryProvider: .claude,
                                         compact: true).onDone)
    }
}
