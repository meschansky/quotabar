import SwiftUI

enum AppIdentity {
    static let name = "LLM Usage"
    static let bundleIdentifier = "com.biswajitbastia.LLMUsage"
    static let minimumSystemVersion = "13.0"
}

@main
struct LLMUsageApp: App {

    @StateObject private var environment = AppEnvironment.forCurrentLaunch()

    var body: some Scene {
        MenuBarExtra {
            MenuBarRoot(environment: environment)
        } label: {
            MenuBarLabel(coordinator: environment.coordinator)
        }
        .menuBarExtraStyle(.window)

        Window(AppIdentity.name, id: DashboardWindow.id) {
            DashboardRoot(environment: environment)
        }
        .defaultSize(width: 920, height: 600)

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
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @State private var states: [ProviderID: ConnectionState] = [:]

    var body: some View {
        OnboardingView(
            providerStates: states,
            onEnableAlerts: { Task { await environment.enableAlerts(true) } },
            onSkipAlerts: { Task { await environment.enableAlerts(false) } },
            onOpenDashboard: { openWindow(id: DashboardWindow.id) },
            onFinish: {
                environment.completeOnboarding()
                dismiss()
            })
            .task { states = await environment.detectProviders() }
    }
}

/// The menu-bar title. No provider trademark appears here — only our own mark.
private struct MenuBarLabel: View {
    @ObservedObject var coordinator: UsageCoordinator

    var body: some View {
        let presentation = MenuBarPresentation(snapshots: coordinator.snapshots,
                                               forecasts: coordinator.forecasts,
                                               advisor: coordinator.advisor)
        HStack(spacing: 3) {
            Image("MenuBarIcon")
                .renderingMode(.template)
            Text(presentation.showsWarning
                 ? "\(presentation.title) !" : presentation.title)
        }
        .accessibilityLabel(presentation.accessibilityLabel)
    }
}

private struct MenuBarRoot: View {
    @ObservedObject var environment: AppEnvironment
    @Environment(\.openWindow) private var openWindow
    @State private var now = Date()

    var body: some View {
        MenuBarView(presentation: presentation,
                    now: now,
                    isRefreshing: environment.coordinator.isRefreshing,
                    lastRefresh: environment.coordinator.lastRefresh,
                    onRefresh: { Task { await environment.coordinator.refresh() } },
                    onOpenDashboard: {
                        openWindow(id: DashboardWindow.id)
                        NSApplication.shared.activate(ignoringOtherApps: true)
                    },
                    onOpenSettings: Self.openSettings,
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

    private var presentation: MenuBarPresentation {
        MenuBarPresentation(snapshots: environment.coordinator.snapshots,
                            forecasts: environment.coordinator.forecasts,
                            advisor: environment.coordinator.advisor,
                            now: now)
    }

    static func openSettings() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        // The selector differs between macOS 13 and 14+.
        let modern = Selector(("showSettingsWindow:"))
        let legacy = Selector(("showPreferencesWindow:"))
        if NSApplication.shared.responds(to: modern) {
            NSApplication.shared.perform(modern, with: nil)
        } else {
            NSApplication.shared.perform(legacy, with: nil)
        }
    }
}

private struct DashboardRoot: View {
    @ObservedObject var environment: AppEnvironment
    @State private var now = Date()
    @State private var series: [ProviderID: HistorySeries] = [:]

    var body: some View {
        DashboardView(presentation: presentation,
                      report: SubscriptionReportPresentation(
                        rows: environment.coordinator.advisor.subscriptions),
                      now: now,
                      seriesProvider: { series[$0] ?? HistorySeries(samples: []) },
                      onOpenSettings: MenuBarRoot.openSettings)
            .task(id: environment.coordinator.lastRefresh) { await loadSeries() }
    }

    private var presentation: MenuBarPresentation {
        MenuBarPresentation(snapshots: environment.coordinator.snapshots,
                            forecasts: environment.coordinator.forecasts,
                            advisor: environment.coordinator.advisor,
                            now: now)
    }

    private func loadSeries() async {
        now = Date()
        let cutoff = now.addingTimeInterval(-14 * 86_400)
        guard let samples = try? await environment.history.samples(since: cutoff) else {
            return
        }
        var built: [ProviderID: HistorySeries] = [:]
        for provider in ProviderID.allCases {
            built[provider] = HistorySeries(
                samples: samples.filter { $0.provider == provider })
        }
        series = built
    }
}

private struct SettingsRoot: View {
    @ObservedObject var environment: AppEnvironment

    var body: some View {
        SettingsView(settings: environment.settings)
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
            defaults: UserDefaults(suiteName: "uifixture-\(fixture.rawValue)")
                ?? .standard)
        return AppEnvironment(settings: settings,
                              history: try? HistoryStore(path: ":memory:"),
                              providers: fixture.providers)
    }
}
