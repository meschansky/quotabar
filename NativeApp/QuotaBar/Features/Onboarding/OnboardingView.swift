import SwiftUI

/// The three pages of the first-run flow.
///
/// There used to be a fourth — "You're all set", followed by a Done button
/// that did nothing but close a window the user had already finished with.
/// The last page now finishes the flow itself.
enum OnboardingPage: Int, CaseIterable, Identifiable, Sendable {
    case privacy
    case providers
    case alerts

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .privacy: "Private by design"
        case .providers: "Choose your AI providers"
        case .alerts: "Warn me before it matters"
        }
    }

    var isLast: Bool { self == .alerts }
    var showsBack: Bool { self != .privacy }
    var advanceTitle: String { isLast ? "Open Dashboard" : "Continue" }
}

/// First-run walkthrough. Declining any step still finishes cleanly.
struct OnboardingView: View {
    /// Local-only discovery results, empty until they arrive.
    var discoveryStates: [ProviderID: ProviderDiscoveryState] = [:]
    var enabledProviders: Set<ProviderID> = []
    var primaryProvider: ProviderID?
    var onSetProviderEnabled: (ProviderID, Bool) -> Void = { _, _ in }
    var onSetPrimaryProvider: (ProviderID) -> Void = { _ in }
    var onCheckAgain: () -> Void = {}
    var onEnableAlerts: () -> Void = {}
    var onSkipAlerts: () -> Void = {}
    var onOpenDashboard: () -> Void = {}
    var onFinish: () -> Void = {}

    @State private var page: OnboardingPage

    init(discoveryStates: [ProviderID: ProviderDiscoveryState] = [:],
         enabledProviders: Set<ProviderID> = [],
         primaryProvider: ProviderID? = nil,
         onSetProviderEnabled: @escaping (ProviderID, Bool) -> Void = { _, _ in },
         onSetPrimaryProvider: @escaping (ProviderID) -> Void = { _ in },
         onCheckAgain: @escaping () -> Void = {},
         onEnableAlerts: @escaping () -> Void = {},
         onSkipAlerts: @escaping () -> Void = {},
         onOpenDashboard: @escaping () -> Void = {},
         onFinish: @escaping () -> Void = {},
         initialPage: OnboardingPage = .privacy) {
        self.discoveryStates = discoveryStates
        self.enabledProviders = enabledProviders
        self.primaryProvider = primaryProvider
        self.onSetProviderEnabled = onSetProviderEnabled
        self.onSetPrimaryProvider = onSetPrimaryProvider
        self.onCheckAgain = onCheckAgain
        self.onEnableAlerts = onEnableAlerts
        self.onSkipAlerts = onSkipAlerts
        self.onOpenDashboard = onOpenDashboard
        self.onFinish = onFinish
        _page = State(initialValue: initialPage)
    }

    var body: some View {
        HStack(spacing: 0) {
            brandPanel
            Rectangle()
                .fill(Color.white.opacity(Palette.hairline))
                .frame(width: 1)
            rightPanel
        }
        .frame(width: 560, height: 420)
        .background(Palette.windowChrome.color)
        .preferredColorScheme(.dark)
    }

    // MARK: - Brand panel

    private var brandPanel: some View {
        VStack(spacing: 12) {
            AppMark(size: 52, cornerRadius: 13)
                .shadow(color: RGB(0x1F7F6C).color.opacity(0.4),
                        radius: 13, y: 10)
            Text(AppIdentity.name)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
            Text("See your AI quota before you hit it.")
                .font(.system(size: 11))
                .lineSpacing(3)
                .multilineTextAlignment(.center)
                .foregroundStyle(Palette.tertiary.color)
                .padding(.horizontal, 18)
        }
        .frame(maxHeight: .infinity)
        .frame(width: 180)
        .background(
            LinearGradient(colors: [Palette.accent.color.opacity(0.14),
                                    Palette.accent.color.opacity(0.03)],
                           startPoint: .top, endPoint: .bottom))
        .accessibilityHidden(true)
    }

    // MARK: - Right panel

    private var rightPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            pageDots
            VStack(alignment: .leading, spacing: 12) {
                pageBody
            }
            .padding(.top, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(page.title)

            Spacer(minLength: 12)
            navigationRow
        }
        .padding(.top, 28)
        .padding(.horizontal, 26)
        .padding(.bottom, 20)
    }

    private var pageDots: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            ForEach(OnboardingPage.allCases) { option in
                Button { page = option } label: {
                    Capsule()
                        .fill(option == page
                              ? Palette.accent.color
                              : Color.white.opacity(0.14))
                        .frame(width: 20, height: 4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Go to \(option.title)")
                .accessibilityAddTraits(option == page ? [.isSelected] : [])
            }
        }
    }

    // MARK: - Pages

    @ViewBuilder
    private var pageBody: some View {
        switch page {
        case .privacy: privacyPage
        case .providers: providersPage
        case .alerts: alertsPage
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 19, weight: .bold))
            .foregroundStyle(Palette.foreground.color)
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Palette.faint.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var privacyPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(OnboardingPage.privacy.title)
            VStack(alignment: .leading, spacing: 10) {
                bullet("Your usage history stays on this Mac. No telemetry, "
                       + "no analytics, no account.")
                bullet("Your prompts and code are never read — only quota "
                       + "numbers and timestamps.")
                bullet("Claude connects to Anthropic for quota. OpenDesign uses "
                       + "your signed-in Vela CLI to fetch its quota.")
            }
            footnote("Every claim is verifiable — see docs/trust.md for the "
                     + "commands.")
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(Palette.accent.color)
                .frame(width: 6, height: 6)
                .padding(.top, 5)
            Text(text)
                .font(.system(size: 13))
                .lineSpacing(2.8)
                .foregroundStyle(Palette.bulletText.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var providersPage: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading(OnboardingPage.providers.title)
            Text("We selected the first supported tool found on this Mac. Add any others you want QuotaBar to track.")
                .font(.system(size: 11))
                .foregroundStyle(Palette.tertiary.color)
                .fixedSize(horizontal: false, vertical: true)
            ProviderManagerView(
                discoveryStates: discoveryStates,
                enabledProviders: enabledProviders,
                primaryProvider: primaryProvider,
                compact: true,
                onSetEnabled: onSetProviderEnabled,
                onSetPrimary: onSetPrimaryProvider,
                onCheckAgain: onCheckAgain)
                .frame(height: 205)
            footnote("Not found? Add a supported provider now and finish its setup later. Unsupported usage sources stay visible as coming soon.")
        }
    }

    private var alertsPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(OnboardingPage.alerts.title)
            Text("At most one notification per provider per reset, and never "
                 + "on an estimated number.")
                .font(.system(size: 13))
                .lineSpacing(3)
                .foregroundStyle(Palette.bulletText.color)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .top, spacing: 10) {
                AppMark(size: 28, cornerRadius: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Claude · 5-hour window at 85%")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.foreground.color)
                    Text("On pace to run out 39m before reset.")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.tertiary.color)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(Color.white.opacity(Palette.groupFill),
                        in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.white.opacity(Palette.cardStroke),
                                  lineWidth: 1)
            }
            .accessibilityElement(children: .combine)

            HStack(spacing: 10) {
                primaryButton("Enable alerts") {
                    onEnableAlerts()
                    finish()
                }
                Button {
                    onSkipAlerts()
                    finish()
                } label: {
                    Text("Not now")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.bulletText.color)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 16)
                        .background(Color.white.opacity(0.09),
                                    in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Not now")
            }
        }
    }

    // MARK: - Navigation

    private var navigationRow: some View {
        HStack {
            if page.showsBack {
                Button("Back") { advance(-1) }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.bulletText.color)
                    .accessibilityLabel("Back")
            }
            Spacer(minLength: 0)
            primaryButton(page.advanceTitle) {
                if page.isLast { finish() } else { advance(1) }
            }
        }
    }

    private func primaryButton(_ title: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.vertical, 6)
                .padding(.horizontal, 18)
                .background(Palette.systemBlue.color,
                            in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func advance(_ delta: Int) {
        let index = min(max(page.rawValue + delta, 0),
                        OnboardingPage.allCases.count - 1)
        page = OnboardingPage(rawValue: index) ?? .privacy
    }

    private func finish() {
        onOpenDashboard()
        onFinish()
    }
}
