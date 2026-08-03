import SwiftUI

/// Grouped preferences form bound to a shared `SettingsStore`.
struct SettingsView: View {
    let settings: SettingsStore
    var onCheckForUpdates: () -> Void = {}
    /// Called after the evidence toggle changes, so the caller can refresh
    /// the context data immediately rather than leaving it stale until the
    /// app is relaunched.
    var onEvidenceToggleChanged: (Bool) -> Void = { _ in }

    @State private var refreshInterval: TimeInterval = 300
    @State private var alertsEnabled = false
    @State private var alertThreshold: Double = 85
    @State private var geminiDailyCap: Int = 1_000
    @State private var launchAtLogin = false
    @State private var automaticUpdates = true
    @State private var evidenceEnabled = false

    var body: some View {
        Form {
            Section("Refresh") {
                Picker("Refresh every", selection: $refreshInterval) {
                    ForEach(
                        SettingsStore.allowedRefreshIntervals,
                        id: \.self
                    ) { interval in
                        Text(refreshLabel(for: interval))
                            .tag(interval)
                    }
                }
                .accessibilityLabel("Refresh every")
                .onChange(of: refreshInterval) { newValue in
                    settings.refreshInterval = newValue
                }
            }

            Section("Alerts") {
                Toggle("Warn me before I run out", isOn: $alertsEnabled)
                    .accessibilityLabel("Warn me before I run out")
                    .onChange(of: alertsEnabled) { newValue in
                        settings.alertsEnabled = newValue
                    }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Alert at \(Int(alertThreshold))%")
                        .accessibilityLabel(
                            "Alert threshold \(Int(alertThreshold)) percent"
                        )
                    Slider(
                        value: $alertThreshold,
                        in: 50...100,
                        step: 5
                    )
                    .disabled(!alertsEnabled)
                    .accessibilityLabel("Alert threshold")
                    .onChange(of: alertThreshold) { newValue in
                        settings.alertThreshold = newValue
                    }
                }
            }

            Section("Gemini") {
                TextField(
                    "Daily request cap",
                    value: $geminiDailyCap,
                    format: .number
                )
                .accessibilityLabel("Daily request cap")
                .onChange(of: geminiDailyCap) { newValue in
                    settings.geminiDailyCap = newValue
                }

                Text(
                    "Gemini publishes no quota, so this is your own"
                        + " plan's limit and every Gemini number is an"
                        + " estimate."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section("Startup") {
                Toggle("Open at login", isOn: $launchAtLogin)
                    .accessibilityLabel("Open at login")
                    .onChange(of: launchAtLogin) { newValue in
                        settings.launchAtLogin = newValue
                    }
            }

            Section("Context") {
                Toggle("Detect unused MCP servers", isOn: $evidenceEnabled)
                    .accessibilityLabel("Detect unused MCP servers")
                    .onChange(of: evidenceEnabled) { newValue in
                        onEvidenceToggleChanged(newValue)
                    }

                Text("""
                    Reads your Claude Code session logs to see which tools you actually \
                    call. Each file is read and parsed in full, but only tool names, \
                    timestamps and token totals are kept — message text never leaves \
                    that step — and nothing is included in a support export.
                    """)
                    .font(.caption)
                    .foregroundStyle(Palette.subdued.color)
            }

            Section("Updates") {
                Toggle(
                    "Check for updates automatically",
                    isOn: $automaticUpdates
                )
                .accessibilityLabel("Check for updates automatically")
                .onChange(of: automaticUpdates) { newValue in
                    settings.automaticUpdates = newValue
                }

                Button("Check Now") {
                    onCheckForUpdates()
                }
                .accessibilityLabel("Check for updates now")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .onAppear {
            refreshInterval = settings.refreshInterval
            alertsEnabled = settings.alertsEnabled
            alertThreshold = settings.alertThreshold
            geminiDailyCap = settings.geminiDailyCap
            launchAtLogin = settings.launchAtLogin
            automaticUpdates = settings.automaticUpdates
            evidenceEnabled = settings.sessionEvidenceEnabled
        }
    }

    private func refreshLabel(for interval: TimeInterval) -> String {
        let minutes = Int(interval / 60)
        if minutes == 1 {
            return "1 minute"
        }
        return "\(minutes) minutes"
    }
}
