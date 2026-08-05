import SwiftUI

enum AppIdentity {
    static let name = "QuotaBar"
    static let bundleIdentifier = "app.quotabar.QuotaBar"
    static let minimumSystemVersion = "13.0"

    /// "v1.0" for the dashboard rail — major and minor only, because the patch
    /// digit is noise at badge size. Returns nil rather than a bare "v" when a
    /// build carries no version string.
    static func versionBadge(shortVersion: String?) -> String? {
        let trimmed = shortVersion?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return nil }
        return "v" + trimmed.split(separator: ".").prefix(2).joined(separator: ".")
    }

    /// The running build's badge, read from the bundle rather than a literal.
    static func versionBadge(bundle: Bundle = .main) -> String? {
        versionBadge(shortVersion: bundle.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
    }

    /// "Version 1.0.0 (214)" for the Updates pane.
    static func versionText(shortVersion: String?, build: String?) -> String {
        let version = shortVersion?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !version.isEmpty else { return "Version unknown" }
        let build = build?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return build.isEmpty ? "Version \(version)"
                             : "Version \(version) (\(build))"
    }

    static func versionText(bundle: Bundle = .main) -> String {
        versionText(
            shortVersion: bundle.object(
                forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            build: bundle.object(forInfoDictionaryKey: "CFBundleVersion")
                as? String)
    }
}

@main
struct QuotaBarApp: App {

    @StateObject private var environment = AppEnvironment.forCurrentLaunch()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra {
            MenuBarRoot(environment: environment)
        } label: {
            MenuBarLabel(coordinator: environment.coordinator,
                         settings: environment.settings,
                         launch: launch)
        }
        .menuBarExtraStyle(.window)

        Window(AppIdentity.name, id: DashboardWindow.id) {
            DashboardRoot(environment: environment)
        }
        .defaultSize(width: 1_080, height: 700)

        Window("Welcome to \(AppIdentity.name)", id: OnboardingWindow.id) {
            OnboardingRoot(environment: environment)
        }
        .defaultSize(width: 520, height: 420)
        .windowResizability(.contentSize)

        Settings {
            SettingsRoot(environment: environment)
        }
    }

    /// First-launch work: start refreshing, and put the welcome window in front
    /// of a user who has just installed a menu-bar app with no Dock icon and
    /// nothing else on screen to click.
    @MainActor
    private func launch() async {
        // Before `start()`, not after: the first refresh waits on provider
        // timeouts, and a first-run user watched an empty screen for ~25s
        // while it did. Onboarding runs its own local discovery anyway.
        if environment.needsOnboarding {
            openWindow(id: OnboardingWindow.id)
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        await environment.start()
    }
}

enum DashboardWindow {
    static let id = "dashboard"
}

enum OnboardingWindow {
    static let id = "onboarding"
}

private struct OnboardingRoot: View {
    @ObservedObject var environment: AppEnvironment
    @ObservedObject private var settings: SettingsStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    init(environment: AppEnvironment) {
        self.environment = environment
        _settings = ObservedObject(wrappedValue: environment.settings)
    }

    var body: some View {
        OnboardingView(
            discoveryStates: environment.discoveryStates,
            enabledProviders: settings.enabledProviderIDs,
            primaryProvider: settings.primaryProviderID,
            onSetProviderEnabled: { provider, enabled in
                Task { await environment.setProviderEnabled(provider, enabled: enabled) }
            },
            onSetPrimaryProvider: environment.setPrimaryProvider,
            onCheckAgain: { Task { await environment.discoverProviders(force: true) } },
            onEnableAlerts: { Task { await environment.enableAlerts(true) } },
            onSkipAlerts: { Task { await environment.enableAlerts(false) } },
            onOpenDashboard: { openWindow(id: DashboardWindow.id) },
            onFinish: {
                environment.completeOnboarding()
                dismiss()
            })
            .task { _ = await environment.discoverProviders() }
    }
}

/// The menu-bar title. No provider trademark appears here — only our own mark.
/// Internal rather than private so a test can prove the rendered status-item
/// image is not blank — the failure mode this indirection exists to prevent.
struct MenuBarLabel: View {
    @ObservedObject var coordinator: UsageCoordinator
    @ObservedObject var settings: SettingsStore
    /// Nil in the test that renders the label on its own; the app always
    /// supplies it, and it is what makes first-launch work run at launch.
    var launch: (() async -> Void)?

    var body: some View {
        let presentation = MenuBarPresentation(snapshots: coordinator.snapshots,
                                               forecasts: coordinator.forecasts,
                                               advisor: coordinator.advisor,
                                               threshold: settings.alertThreshold,
                                               enabledProviders: settings.enabledProviderIDs)
        let item = presentation.menuBarItem(mode: settings.menuBarDisplayMode)
        // A MenuBarExtra label is rasterised into the status item's button,
        // which only takes Text and Image — handing it drawn shapes yields an
        // empty item. Rendering our own bars to an image keeps the zone colour
        // that a template image would throw away.
        Image(nsImage: Self.image(for: item))
            .accessibilityLabel(presentation.accessibilityLabel)
            // The label is built at launch; the popover's content is not built
            // until it is first opened. Launch work hangs off this view or a
            // fresh install sits idle — no refresh, no onboarding — until the
            // user happens to click the status item.
            .task { await launch?() }
    }

    @ViewBuilder
    private static func content(
        for item: MenuBarPresentation.MenuBarItem
    ) -> some View {
        HStack(spacing: 5) {
            if item.showsIcon {
                HStack(alignment: .bottom, spacing: 1.5) {
                    ForEach([CGFloat(5), 8, 11], id: \.self) { height in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(item.iconTint.color.opacity(item.iconOpacity))
                            .frame(width: 3, height: height)
                    }
                }
                .frame(height: 11, alignment: .bottom)
            }
            if item.showsPercent {
                Text(item.text)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(item.textTint.color.opacity(item.textOpacity))
            }
        }
        .padding(.vertical, item.hasCriticalBackground ? 3 : 0)
        .padding(.horizontal, item.hasCriticalBackground ? 7 : 0)
        .background(item.hasCriticalBackground
                    ? Palette.over.color.opacity(0.16) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5))
    }

    static func image(for item: MenuBarPresentation.MenuBarItem) -> NSImage {
        let renderer = ImageRenderer(content: content(for: item))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        guard let image = renderer.nsImage else { return NSImage() }
        // Semantic colours are drawn as-is; everything else stays a template so
        // macOS inverts it for a light menu bar.
        image.isTemplate = !item.usesSemanticColour
        return image
    }
}

private struct MenuBarRoot: View {
    @ObservedObject var environment: AppEnvironment
    @ObservedObject private var settings: SettingsStore
    // Nested ObservableObjects do not forward change notifications through
    // AppEnvironment, so Continuity is observed directly or its updates only
    // land on the next unrelated redraw.
    @ObservedObject private var continuity: ContinuityCoordinator
    @ObservedObject private var spikeGuard: SpikeGuardCoordinator
    @Environment(\.openWindow) private var openWindow
    @State private var now = Date()

    init(environment: AppEnvironment) {
        self.environment = environment
        _settings = ObservedObject(wrappedValue: environment.settings)
        _continuity = ObservedObject(wrappedValue: environment.continuity)
        _spikeGuard = ObservedObject(wrappedValue: environment.spikeGuard)
    }

    var body: some View {
        MenuBarView(presentation: presentation,
                    now: now,
                    connectionStates: environment.connectionStates,
                    isRefreshing: environment.coordinator.isRefreshing,
                    lastRefresh: environment.coordinator.lastRefresh,
                    continuitySuggestion: continuitySuggestion,
                    spikeGuard: spike?.presentation,
                    onRefresh: { Task { await environment.coordinator.refresh() } },
                    onOpenDashboard: {
                        openWindow(id: DashboardWindow.id)
                        NSApplication.shared.activate(ignoringOtherApps: true)
                    },
                    onPrepareContinuity: {
                        environment.dashboardSelection = .continuity
                        openWindow(id: DashboardWindow.id)
                        NSApplication.shared.activate(ignoringOtherApps: true)
                    },
                    onSpikeGuardAction: { action in
                        guard let provider = spike?.provider else { return }
                        Task {
                            await environment.performSpikeGuardAction(
                              action, provider: provider)
                        }
                    },
                    onSpikeGuardViewProvider: {
                        guard let provider = spike?.provider else { return }
                        environment.dashboardSelection = .provider(provider)
                        openWindow(id: DashboardWindow.id)
                        NSApplication.shared.activate(ignoringOtherApps: true)
                    },
                    onSpikeGuardCopy: {
                        guard let provider = spike?.provider else { return }
                        environment.copySpikeGuardGuidance(for: provider)
                    },
                    onQuit: { NSApplication.shared.terminate(nil) })
            // Fallback for a macOS where the status-item label's task does not
            // run until the popover opens. `start()` and the window id are both
            // idempotent, so running it from either side is safe.
            .task {
                await environment.start()
                if environment.needsOnboarding {
                    openWindow(id: OnboardingWindow.id)
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
            }
            // Countdowns would otherwise freeze at the last refresh.
            .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) {
                now = $0
            }
    }

    private var continuitySuggestion: ContinuitySuggestion? {
        guard settings.continuityEnabled else { return nil }
        if case .ready(_, let suggestion) = environment.continuity.state {
            return suggestion
        }
        return nil
    }

    /// The one live spike the popover shows, and which provider it belongs to —
    /// resolved together so an action can never be applied to a different
    /// provider than the card the user read. Providers are considered in the
    /// catalogue's order, so two at once is deterministic rather than whichever
    /// dictionary key came first.
    private var spike: (provider: ProviderID,
                        presentation: SpikeGuardPresentation)? {
        ProviderCatalog.ordered(settings.enabledProviderIDs)
            .lazy
            .compactMap { provider in
                environment.spikeGuardPresentation(for: provider, now: now)
                    .map { (provider: provider, presentation: $0) }
            }
            .first { MenuBarView.showsInPopover($0.presentation.state) }
    }

    private var presentation: MenuBarPresentation {
        MenuBarPresentation(snapshots: environment.coordinator.snapshots,
                            forecasts: environment.coordinator.forecasts,
                            advisor: environment.coordinator.advisor,
                            threshold: settings.alertThreshold,
                            enabledProviders: settings.enabledProviderIDs,
                            now: now)
    }

}

private struct DashboardRoot: View {
    @ObservedObject var environment: AppEnvironment
    @ObservedObject private var settings: SettingsStore
    /// See MenuBarRoot: without this, preparing and closing a handoff only
    /// showed up when some other publisher happened to redraw the page.
    @ObservedObject private var continuity: ContinuityCoordinator
    /// Same reason as Continuity: a nested ObservableObject does not forward
    /// its changes through AppEnvironment, so a finished scan would otherwise
    /// wait for an unrelated redraw.
    @ObservedObject private var activity: ActivityAttributionCoordinator
    /// Same reason again: Spike Guard publishes its own state, and without this
    /// a spike would appear only when something else redrew the page.
    @ObservedObject private var spikeGuard: SpikeGuardCoordinator
    @State private var now = Date()
    @State private var series: [ProviderID: HistorySeries] = [:]
    /// Which quota window each provider's breakdown is showing. Per provider,
    /// because a 5-hour and a weekly window are separate attributions.
    @State private var activityWindow: [ProviderID: String] = [:]

    init(environment: AppEnvironment) {
        self.environment = environment
        _settings = ObservedObject(wrappedValue: environment.settings)
        _continuity = ObservedObject(wrappedValue: environment.continuity)
        _activity = ObservedObject(wrappedValue: environment.activity)
        _spikeGuard = ObservedObject(wrappedValue: environment.spikeGuard)
    }

    var body: some View {
        DashboardView(presentation: presentation,
                      report: SubscriptionReportPresentation(
                        rows: environment.coordinator.advisor.subscriptions,
                        periodPeaks: SubscriptionEngine()
                            .peaks(periods: settings.periodTrackers)),
                      subscriptionValue: subscriptionValue,
                      context: environment.context,
                      overview: overview,
                      now: now,
                      snapshots: environment.coordinator.snapshots,
                      advisor: environment.coordinator.advisor,
                      todayPlan: todayPlan,
                      currentGoalHours: goalHours,
                      onAdjustGoal: { settings.setDailyWorkGoal($0, now: now) },
                      isRefreshing: environment.coordinator.isRefreshing,
                      lastRefresh: environment.coordinator.lastRefresh,
                      discoveryStates: environment.discoveryStates,
                      enabledProviders: settings.enabledProviderIDs,
                      primaryProvider: settings.primaryProviderID,
                      onSetProviderEnabled: { provider, enabled in
                          Task { await environment.setProviderEnabled(provider, enabled: enabled) }
                      },
                      onSetPrimaryProvider: environment.setPrimaryProvider,
                      onCheckProvidersAgain: {
                          Task { await environment.discoverProviders(force: true) }
                      },
                      selectionBinding: $environment.dashboardSelection,
                      seriesProvider: { series[$0] ?? HistorySeries(samples: []) },
                      continuityPresentation: ContinuityPresentation.make(
                        state: environment.continuity.state,
                        draft: environment.continuity.draft,
                        preview: environment.continuity.preview,
                        now: now,
                        relays: environment.continuity.relays),
                      continuityDraft: environment.continuity.draft,
                      continuityPreview: environment.continuity.preview,
                      continuityEvidence: environment.continuity.workspaceEvidence,
                      continuitySelectedSessionID: environment.continuity.selectedSessionID,
                      continuityIsPreparing: environment.continuity.isPreparing,
                      onContinuityEnable: {
                          Task { await environment.setContinuityEnabled(true) }
                      },
                      onContinuityRefresh: {
                          Task { await environment.refreshContinuity() }
                      },
                      onContinuitySelectSession: { id in
                          Task {
                              let target = suggestedTarget
                                  ?? .codex
                              await environment.continuity.prepare(
                                sessionID: id, target: target)
                          }
                      },
                      onContinuitySelectTarget: { target in
                          environment.continuity.selectTarget(target)
                      },
                      onContinuityPrepare: {
                          Task {
                              guard case .ready(let sessions, let suggestion) =
                                        environment.continuity.state,
                                    let session = sessions.first
                              else { return }
                              let target = suggestion?.target ?? .codex
                              await environment.continuity.prepare(
                                sessionID: session.id, target: target)
                          }
                      },
                      onContinuityUpdateDraft: { draft in
                          environment.continuity.updateDraft(draft)
                      },
                      onContinuityDismissPreview: {
                          environment.continuity.dismissPreview()
                      },
                      onContinuityCopyHandoff: {
                          // Tracking starts only once the pack actually reached
                          // the clipboard — never merely from opening a preview.
                          if let pack = environment.continuity.preview,
                             environment.handoffActions.copyHandoff(pack) {
                              environment.continuity.beginRelay(afterCopying: pack)
                          }
                      },
                      onContinuityCopyCommand: {
                          if let pack = environment.continuity.preview {
                              _ = environment.handoffActions.copyLaunchCommand(pack)
                          }
                      },
                      onContinuityOpenTerminal: {
                          _ = environment.handoffActions.openTerminal()
                      },
                      onContinuityPrepareReturn: { relayID in
                          Task {
                              await environment.continuity.prepareReturnHandoff(
                                relayID: relayID)
                          }
                      },
                      onContinuityConfirmRelaySession: { relayID, sessionID in
                          environment.continuity.confirmRelaySession(
                            relayID: relayID, sessionID: sessionID)
                      },
                      onContinuityRejectRelaySession: { relayID, sessionID in
                          environment.continuity.rejectRelaySession(
                            relayID: relayID, sessionID: sessionID)
                      },
                      onContinuityCompleteRelay: { relayID in
                          environment.continuity.completeRelay(relayID: relayID)
                      },
                      onContinuityStopTrackingRelay: { relayID in
                          environment.continuity.stopTrackingRelay(relayID: relayID)
                      },
                      activityProvider: activityPresentation(for:),
                      onEnableActivity: {
                          Task { await environment.setActivityBreakdownEnabled(true) }
                      },
                      onSelectActivityWindow: { provider, label in
                          activityWindow[provider] = label
                      },
                      spikeGuardProvider: {
                          environment.spikeGuardPresentation(for: $0, now: now)
                      },
                      onSpikeGuardAction: { provider, action in
                          Task {
                              await environment.performSpikeGuardAction(
                                action, provider: provider)
                          }
                      },
                      onSpikeGuardCopy: { provider in
                          environment.copySpikeGuardGuidance(for: provider)
                      })
            .task(id: environment.coordinator.lastRefresh) { await loadSeries() }
    }

    /// The card's inputs, assembled from published coordinator state. No value
    /// is computed here: `ActivityBreakdownPresentation` owns every string.
    private func activityPresentation(
        for provider: ProviderID
    ) -> ActivityBreakdownPresentation? {
        let snapshot = environment.coordinator.snapshots
            .first { $0.provider == provider }
        let label = activityWindow[provider] ?? snapshot?.windows.first?.label
        return ActivityBreakdownPresentation.make(
            provider: provider,
            selectedLabel: label,
            enabled: settings.activityBreakdownEnabled,
            providerState: activity.providerStates[provider] ?? .disabled,
            snapshot: snapshot,
            breakdown: label.flatMap {
                activity.breakdown(provider: provider, label: $0)
            })
    }

    private var suggestedTarget: ProviderID? {
        if case .ready(_, let suggestion) = environment.continuity.state {
            return suggestion?.target
        }
        return nil
    }

    private var presentation: MenuBarPresentation {
        MenuBarPresentation(snapshots: environment.coordinator.snapshots,
                            forecasts: environment.coordinator.forecasts,
                            advisor: environment.coordinator.advisor,
                            threshold: settings.alertThreshold,
                            enabledProviders: settings.enabledProviderIDs,
                            now: now)
    }

    /// Today's goal, or whatever the plan resolved to when none is set.
    private var goalHours: Double {
        settings.dailyWorkGoal(now: now)?.targetHours
            ?? todayPlanModel.targetHours
    }

    private var todayPlanModel: DailyPlan {
        DailyPlanEngine().plan(
            userTargetHours: settings.dailyWorkGoal(now: now)?.targetHours,
            snapshots: environment.coordinator.snapshots,
            forecasts: environment.coordinator.forecasts,
            advisor: environment.coordinator.advisor,
            now: now, calendar: .current)
    }

    private var todayPlan: TodayPlanPresentation {
        TodayPlanPresentation(plan: todayPlanModel, now: now)
    }

    /// Coaching from the same evidence the report already uses.
    private var subscriptionValue: SubscriptionValuePresentation {
        let approximate = Set(environment.coordinator.snapshots
            .filter(\.isApproximate).map(\.provider))
        let summary = SubscriptionValueEngine().assess(
            rows: environment.coordinator.advisor.subscriptions,
            periods: settings.periodTrackers,
            plans: settings.plans,
            approximateProviders: approximate,
            now: now)
        return SubscriptionValuePresentation(summary: summary)
    }

    private var overview: OverviewPresentation {
        OverviewPresentation(
            snapshots: environment.coordinator.snapshots,
            forecasts: environment.coordinator.forecasts,
            advisor: environment.coordinator.advisor,
            threshold: settings.alertThreshold,
            subscriptionRows: environment.coordinator.advisor.subscriptions,
            providers: ProviderCatalog.ordered(settings.enabledProviderIDs),
            now: now)
    }

    private func loadSeries() async {
        now = Date()
        let cutoff = now.addingTimeInterval(-14 * 86_400)
        guard let samples = try? await environment.history.samples(since: cutoff) else {
            return
        }
        var built: [ProviderID: HistorySeries] = [:]
        for provider in ProviderCatalog.entries.map(\.id) {
            let mine = samples.filter { $0.provider == provider }
            // One window per chart. Claude reports two, recorded at the same
            // instants, and plotting both drew a comb of vertical strokes
            // instead of a line.
            let windows = environment.coordinator.snapshots
                .first { $0.provider == provider }?.windows ?? []
            built[provider] = HistorySeries(
                samples: mine,
                label: HistorySeries.plottedLabel(windows: windows, samples: mine))
        }
        series = built
    }
}

private struct SettingsRoot: View {
    @ObservedObject var environment: AppEnvironment

    var body: some View {
        SettingsView(settings: environment.settings,
                     onEvidenceToggleChanged: { enabled in
                         Task { await environment.setSessionEvidenceEnabled(enabled) }
                     },
                     onContinuityToggleChanged: { enabled in
                         Task { await environment.setContinuityEnabled(enabled) }
                     },
                     onActivityBreakdownToggleChanged: { enabled in
                         Task { await environment.setActivityBreakdownEnabled(enabled) }
                     },
                     onDeleteActivityHistory: {
                         Task { await environment.deleteActivityHistory() }
                     },
                     onSpikeGuardToggleChanged: { enabled in
                         Task { await environment.setSpikeGuardEnabled(enabled) }
                     },
                     onClearSpikeGuardHistory: {
                         Task { await environment.clearSpikeGuardHistory() }
                     },
                     connectionStates: environment.connectionStates)
    }
}

extension AppEnvironment {
    /// Honours `-uiFixture`, so a fixture launch never opens the real database
    /// or reads real credentials.
    static func forCurrentLaunch() -> AppEnvironment {
        guard let fixture = UIFixture.fromLaunchArguments() else {
            return AppEnvironment()
        }
        let settings = SettingsStore(
            defaults: Self.cleanFixtureDefaults(named: fixture.rawValue))
        // A fixture launch is a canned state, not a first run. Onboarding now
        // opens at launch, so without this every fixture test would have to
        // dismiss it first; the flow's own tests ask for it with
        // -showOnboarding, which `needsOnboarding` honours regardless.
        settings.hasCompletedOnboarding = true
        fixture.seed(settings)
        // A fixture home that does not exist, so even an enabled consent in the
        // fixture's own defaults suite cannot reach a real transcript.
        let syntheticHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-uifixture-\(fixture.rawValue)",
                                    isDirectory: true)
        return AppEnvironment(settings: settings,
                              history: try? HistoryStore(path: ":memory:"),
                              providers: fixture.providers,
                              discoveryService: fixture.discoveryService,
                              homeDirectory: syntheticHome,
                              activitySources: fixture.activitySources,
                              launchSeed: { await fixture.seedHistory($0) })
    }

    private static func cleanFixtureDefaults(named fixture: String) -> UserDefaults {
        let suite = "uifixture-\(fixture)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}
