import SwiftUI
import XCTest
@testable import QuotaBar

/// Renders every settings pane offscreen and checks the controls write through
/// to the store they are bound to.
@MainActor
final class SettingsViewTests: XCTestCase {

    private func store() -> SettingsStore {
        let suite = "settings-view-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return SettingsStore(defaults: defaults)
    }

    func testEveryPaneRenders() {
        let settings = store()
        for pane in SettingsPane.allCases {
            let renderer = ImageRenderer(content:
                SettingsView(settings: settings, initialPane: pane)
                    .environment(\.colorScheme, .dark))
            XCTAssertNotNil(renderer.cgImage, "\(pane) failed to lay out")
        }
    }

    func testProviderSpecificControlsOnlyShowEnabledProviders() {
        let settings = store()
        settings.replaceProviderSelection(enabled: [.grok, .claude],
                                          primary: .claude)
        let view = SettingsView(settings: settings, initialPane: .providers)

        XCTAssertEqual(view.visibleProviders, [.claude, .grok])
        settings.setProviderEnabled(.claude, enabled: false)
        XCTAssertEqual(view.visibleProviders, [.grok])
    }

    /// Moving the threshold has to reach the store, because every capacity bar
    /// in the app takes its red zone from it.
    func testTheThresholdWritesThroughToTheStore() {
        let settings = store()
        XCTAssertEqual(settings.alertThreshold, UsageThresholds.warningPercent)
        settings.alertThreshold = 60
        XCTAssertEqual(settings.alertThreshold, 60)
        XCTAssertEqual(Palette.zone(percent: 62, threshold: settings.alertThreshold),
                       Palette.over)
    }

    func testPerProviderAlertsDefaultToOnAndRoundTrip() {
        let settings = store()
        XCTAssertTrue(ProviderID.allCases.allSatisfy(settings.alertsEnabled))
        settings.setAlertsEnabled(false, for: .grok)
        XCTAssertFalse(settings.alertsEnabled(for: .grok))
        XCTAssertTrue(settings.alertsEnabled(for: .claude))
    }

    func testTheMenuBarModeRoundTrips() {
        let settings = store()
        XCTAssertEqual(settings.menuBarDisplayMode, .iconAndPercent)
        settings.menuBarDisplayMode = .percent
        XCTAssertEqual(settings.menuBarDisplayMode, .percent)
    }

    /// The Gemini cap has no home in the prototype but is the denominator for
    /// every Gemini number, so the Providers pane has to keep it.
    func testTheGeminiDailyCapSurvivesTheRedesign() {
        let settings = store()
        XCTAssertEqual(settings.geminiDailyCap,
                       SettingsStore.defaultGeminiDailyCap)
        settings.geminiDailyCap = 2_500
        XCTAssertEqual(settings.geminiDailyCap, 2_500)
    }

    func testPlanEditsReachTheStore() {
        let settings = store()
        settings.plans[.codex] = PlanEditing.updating(settings.plans[.codex],
                                                      planName: "Plus")
        settings.plans[.codex] = PlanEditing.updating(settings.plans[.codex],
                                                      priceText: "20")
        XCTAssertEqual(settings.plans[.codex]?.name, "Plus")
        XCTAssertEqual(settings.plans[.codex]?.monthlyCost, Decimal(20))
    }

    /// The evidence toggle rescans immediately rather than waiting for a
    /// relaunch, which was a deliberate earlier fix.
    func testTheEvidenceToggleStillReportsThroughItsCallback() {
        var reported: [Bool] = []
        let view = SettingsView(settings: store(),
                                onEvidenceToggleChanged: { reported.append($0) })
        view.onEvidenceToggleChanged(true)
        view.onEvidenceToggleChanged(false)
        XCTAssertEqual(reported, [true, false])
    }

    /// Activity Breakdown has its own consent, its own delete action, and no
    /// coupling to the Context or Continuity toggles beside it.
    func testTheActivityToggleAndDeleteReportThroughTheirOwnCallbacks() {
        let settings = store()
        var toggled: [Bool] = []
        var deletes = 0
        var evidence: [Bool] = []
        var continuity: [Bool] = []
        let view = SettingsView(
            settings: settings,
            onEvidenceToggleChanged: { evidence.append($0) },
            onContinuityToggleChanged: { continuity.append($0) },
            onActivityBreakdownToggleChanged: { toggled.append($0) },
            onDeleteActivityHistory: { deletes += 1 })

        view.onActivityBreakdownToggleChanged(true)
        view.onActivityBreakdownToggleChanged(false)
        view.onDeleteActivityHistory()

        XCTAssertEqual(toggled, [true, false])
        XCTAssertEqual(deletes, 1)
        XCTAssertTrue(evidence.isEmpty,
                      "activity consent must not drive Context evidence")
        XCTAssertTrue(continuity.isEmpty,
                      "activity consent must not drive Continuity")
    }

    func testTheActivityPaneNamesItsSourcesAndItsLimits() {
        let settings = store()
        let renderer = ImageRenderer(content:
            SettingsView(settings: settings, initialPane: .activity)
                .environment(\.colorScheme, .dark))
        XCTAssertNotNil(renderer.cgImage)

        let copy = SettingsView.activityPaneCopy
        XCTAssertTrue(copy.contains("Claude"), copy)
        XCTAssertTrue(copy.contains("Codex"), copy)
        XCTAssertTrue(copy.contains("this Mac"), copy)
        XCTAssertTrue(copy.contains("never stored or sent"), copy)
        XCTAssertTrue(copy.contains("Grok"), copy)
        XCTAssertTrue(copy.contains("Gemini"), copy)
    }

    /// Spike Guard's consent is its own in both directions, and so is its
    /// delete: clearing spike events must not touch activity rows.
    func testTheSpikeGuardToggleAndClearReportThroughTheirOwnCallbacks() {
        var toggled: [Bool] = []
        var clears = 0
        var activityToggles: [Bool] = []
        var activityDeletes = 0
        let view = SettingsView(
            settings: store(),
            onActivityBreakdownToggleChanged: { activityToggles.append($0) },
            onDeleteActivityHistory: { activityDeletes += 1 },
            onSpikeGuardToggleChanged: { toggled.append($0) },
            onClearSpikeGuardHistory: { clears += 1 })

        view.onSpikeGuardToggleChanged(true)
        view.onSpikeGuardToggleChanged(false)
        view.onClearSpikeGuardHistory()

        XCTAssertEqual(toggled, [true, false])
        XCTAssertEqual(clears, 1)
        XCTAssertTrue(activityToggles.isEmpty,
                      "Spike Guard consent must not drive Activity Breakdown")
        XCTAssertEqual(activityDeletes, 0,
                       "clearing spike events must not delete activity rows")
    }

    /// The pane has to say the two things a reader cannot verify for
    /// themselves: project names exist only in memory, and the consent is
    /// separate from the feature above it.
    func testSettingsExplainsTransientProjectNamesAndIndependentConsent() {
        let settings = store()
        settings.spikeGuardEnabled = true
        let renderer = ImageRenderer(content:
            SettingsView(settings: settings, initialPane: .activity)
                .environment(\.colorScheme, .dark))
        XCTAssertNotNil(renderer.cgImage)

        let copy = SettingsView.spikeGuardCopy
        XCTAssertTrue(copy.contains("Project names"), copy)
        XCTAssertTrue(copy.contains("memory"), copy)
        XCTAssertTrue(copy.contains("your own history"), copy)
        XCTAssertNotEqual(copy, SettingsView.activityPaneCopy)
    }

    func testSpikeGuardIsOffUntilTheUserTurnsItOn() {
        XCTAssertFalse(store().spikeGuardEnabled)
    }

    func testTheCheckNowButtonReportsThroughItsCallback() {
        var checks = 0
        let view = SettingsView(settings: store(),
                                onCheckForUpdates: { checks += 1 })
        view.onCheckForUpdates()
        XCTAssertEqual(checks, 1)
    }
}
