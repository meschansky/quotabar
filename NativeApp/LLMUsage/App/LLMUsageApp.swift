import SwiftUI

enum AppIdentity {
    static let name = "LLM Usage"
    static let bundleIdentifier = "com.biswajitbastia.LLMUsage"
    static let minimumSystemVersion = "13.0"
}

@main
struct LLMUsageApp: App {

    @StateObject private var environment = AppEnvironment.forCurrentLaunch()
    @State private var now = Date()

    private var presentation: MenuBarPresentation {
        MenuBarPresentation(snapshots: environment.coordinator.snapshots,
                            forecasts: environment.coordinator.forecasts,
                            advisor: environment.coordinator.advisor,
                            now: now)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(presentation: presentation,
                        now: now,
                        isRefreshing: environment.coordinator.isRefreshing,
                        lastRefresh: environment.coordinator.lastRefresh,
                        onRefresh: { Task { await environment.coordinator.refresh() } },
                        onOpenDashboard: openDashboard,
                        onOpenSettings: openSettings,
                        onQuit: { NSApplication.shared.terminate(nil) })
                .task { await environment.start() }
                // Countdowns would otherwise freeze at the last refresh.
                .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) {
                    now = $0
                }
        } label: {
            // No provider trademark in the top-level label — only our own mark.
            HStack(spacing: 3) {
                Image("MenuBarIcon")
                    .renderingMode(.template)
                Text(presentation.showsWarning
                     ? "\(presentation.title) !" : presentation.title)
            }
            .accessibilityLabel(presentation.accessibilityLabel)
        }
        .menuBarExtraStyle(.window)
    }

    private func openDashboard() {
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    private func openSettings() {
        NSApplication.shared.activate(ignoringOtherApps: true)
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
