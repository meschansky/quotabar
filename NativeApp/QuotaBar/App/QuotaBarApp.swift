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

    var body: some Scene {
        MenuBarExtra {
            MenuBarRoot(environment: environment)
        } label: {
            MenuBarLabel(coordinator: environment.coordinator,
                         settings: environment.settings)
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
    @Environment(\.openWindow) private var openWindow
    @State private var now = Date()

    init(environment: AppEnvironment) {
        self.environment = environment
        _settings = ObservedObject(wrappedValue: environment.settings)
        _continuity = ObservedObject(wrappedValue: environment.continuity)
    }

    var body: some View {
        MenuBarView(presentation: presentation,
                    now: now,
                    connectionStates: environment.connectionStates,
                    isRefreshing: environment.coordinator.isRefreshing,
                    lastRefresh: environment.coordinator.lastRefresh,
                    continuitySuggestion: continuitySuggestion,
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
                    onQuit: { NSApplication.shared.terminate(nil) })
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
    @State private var now = Date()
    @State private var series: [ProviderID: HistorySeries] = [:]

    init(environment: AppEnvironment) {
        self.environment = environment
        _settings = ObservedObject(wrappedValue: environment.settings)
        _continuity = ObservedObject(wrappedValue: environment.continuity)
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
                        now: now),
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
                          if let pack = environment.continuity.preview {
                              _ = environment.handoffActions.copyHandoff(pack)
                          }
                      },
                      onContinuityCopyCommand: {
                          if let pack = environment.continuity.preview {
                              _ = environment.handoffActions.copyLaunchCommand(pack)
                          }
                      },
                      onContinuityOpenTerminal: {
                          _ = environment.handoffActions.openTerminal()
                      })
            .task(id: environment.coordinator.lastRefresh) { await loadSeries() }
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
            built[provider] = HistorySeries(
                samples: samples.filter { $0.provider == provider })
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
        fixture.seed(settings)
        return AppEnvironment(settings: settings,
                              history: try? HistoryStore(path: ":memory:"),
                              providers: fixture.providers,
                              discoveryService: fixture.discoveryService)
    }

    private static func cleanFixtureDefaults(named fixture: String) -> UserDefaults {
        let suite = "uifixture-\(fixture)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}
