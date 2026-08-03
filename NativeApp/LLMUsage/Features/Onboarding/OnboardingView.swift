import SwiftUI

/// First-run walkthrough. Declining any step still finishes cleanly.
struct OnboardingView: View {
    /// Detection results, empty until they arrive.
    var providerStates: [ProviderID: ConnectionState] = [:]
    var onEnableAlerts: () -> Void = {}
    var onSkipAlerts: () -> Void = {}
    var onOpenDashboard: () -> Void = {}
    var onFinish: () -> Void = {}

    @State private var page = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            pageBody
                .accessibilityElement(children: .contain)
                .accessibilityLabel(pageTitle)

            Spacer()

            pageIndicator

            navigationRow
        }
        .padding(28)
        .frame(width: 520, height: 420)
    }

    // MARK: - Pages

    @ViewBuilder
    private var pageBody: some View {
        switch page {
        case 0:
            privacyPage
        case 1:
            providersPage
        case 2:
            alertsPage
        default:
            readyPage
        }
    }

    private var privacyPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Private by design")
                .font(.title2)
                .bold()

            bulletRow(
                symbol: "lock.fill",
                text: "Your usage history stays on this Mac."
            )
            bulletRow(
                symbol: "network.slash",
                text: "No telemetry, no analytics, no account."
            )
            bulletRow(
                symbol: "doc.text.magnifyingglass",
                text: "Your prompts and code are never read."
            )

            Text(
                "The only outbound request is to Anthropic, to ask"
                    + " for your own Claude usage."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var providersPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your providers")
                .font(.title2)
                .bold()

            ForEach(ProviderID.allCases, id: \.self) { provider in
                HStack {
                    Text(provider.displayName)
                        .font(.callout)
                    Spacer()
                    statusChip(for: providerStates[provider])
                }
            }

            Text(
                "Gemini has no published quota, so its figures are"
                    + " always an estimate."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var alertsPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Alerts")
                .font(.title2)
                .bold()

            Text(
                "LLM Usage can warn you before a window runs out, at"
                    + " most once per provider per reset. It never"
                    + " alerts on estimated numbers."
            )
            .font(.callout)

            HStack(spacing: 12) {
                Button("Enable alerts") {
                    onEnableAlerts()
                    page += 1
                }
                .accessibilityLabel("Enable alerts")

                Button("Not now") {
                    onSkipAlerts()
                    page += 1
                }
                .accessibilityLabel("Not now")
            }

            Text("You can change this any time in Settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var readyPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("You're all set")
                .font(.title2)
                .bold()

            Text("Look for the icon in your menu bar.")
                .font(.callout)

            Image(systemName: "menubar.arrow.up.rectangle")
                .font(.largeTitle)

            HStack(spacing: 12) {
                Button("Open Dashboard") {
                    onOpenDashboard()
                    onFinish()
                }
                .accessibilityLabel("Open Dashboard")

                Button("Done") {
                    onFinish()
                }
                .accessibilityLabel("Done")
            }
        }
    }

    // MARK: - Chrome

    private var pageIndicator: some View {
        HStack(spacing: 8) {
            ForEach(0..<4, id: \.self) { index in
                Circle()
                    .fill(index == page ? .primary : .quaternary)
                    .frame(width: 6, height: 6)
            }
        }
        .accessibilityHidden(true)
    }

    private var navigationRow: some View {
        HStack {
            if page > 0 {
                Button("Back") {
                    page -= 1
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Back")
            }

            Spacer()

            if page < 2 {
                Button("Continue") {
                    page += 1
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel("Continue")
            }
        }
    }

    // MARK: - Helpers

    private var pageTitle: String {
        switch page {
        case 0: "Private by design"
        case 1: "Your providers"
        case 2: "Alerts"
        default: "You're all set"
        }
    }

    @ViewBuilder
    private func statusChip(for state: ConnectionState?) -> some View {
        switch state {
        case .connected:
            Text("Connected")
                .font(.caption)
                .foregroundStyle(.green)
        case .needsLogin(_):
            Text("Needs login")
                .font(.caption)
                .foregroundStyle(.orange)
        case .notInstalled:
            Text("Not installed")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .unavailable(_):
            Text("Unavailable")
                .font(.caption)
                .foregroundStyle(.orange)
        case nil:
            Text("Checking…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func bulletRow(symbol: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
            Text(text)
                .font(.callout)
        }
    }
}
