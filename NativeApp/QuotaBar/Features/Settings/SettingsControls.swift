import SwiftUI

/// The settings window's panes.
enum SettingsPane: String, CaseIterable, Identifiable, Sendable {
    case general
    case alerts
    case providers
    case context
    case activity
    case continuity
    case updates

    static let `default` = SettingsPane.general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .alerts: "Alerts"
        case .providers: "Providers"
        case .context: "Context"
        case .activity: "Activity"
        case .continuity: "Continuity"
        case .updates: "Updates"
        }
    }

    var glyph: String {
        switch self {
        case .general: "⚙"
        case .alerts: "!"
        case .providers: "◇"
        case .context: "{}"
        case .activity: "≋"
        case .continuity: "⇄"
        case .updates: "↻"
        }
    }

    /// Distinct per pane, so the sidebar is scannable by colour before it is
    /// readable by label.
    var tileColour: RGB {
        switch self {
        case .general: RGB(0x5F6672)
        case .alerts: Palette.over
        case .providers: Palette.systemBlue
        case .context: RGB(0x8A63D2)
        case .activity: RGB(0xD86FA6)
        case .continuity: RGB(0x2F9E8F)
        case .updates: Palette.ok
        }
    }
}

/// What the app says beside a provider in the Providers pane.
///
/// A connected provider still discloses how its number is obtained, because
/// "connected" and "measured" are not the same claim.
enum ProviderConnectionLabel {
    static func text(_ provider: ProviderID, state: ConnectionState?) -> String {
        switch state {
        case .connected: "Connected · \(provider.usageProvenance)"
        case .needsLogin: "Needs login"
        case .notInstalled: "Not installed"
        case .unavailable: "Unavailable"
        case nil: "Checking…"
        }
    }

    /// The chip form used in onboarding, where the row is too narrow to carry
    /// the provenance clause as well.
    static func shortText(_ provider: ProviderID,
                          state: ConnectionState?) -> String {
        state == .connected ? "Connected" : text(provider, state: state)
    }

    /// An estimate is amber even when the CLI is perfectly reachable: the
    /// caution is about the number, not the connection.
    static func tint(_ provider: ProviderID, state: ConnectionState?) -> RGB {
        switch state {
        case .connected:
            provider == .gemini ? Palette.watch : Palette.ok
        case .needsLogin, .unavailable:
            Palette.watch
        case .notInstalled, nil:
            Palette.tertiary
        }
    }
}

/// Reading and writing the one price the app will ever show.
///
/// Nothing here guesses: an unparseable field leaves the stored price alone
/// rather than becoming zero, because a wrong price produces a wrong verdict
/// about real money.
enum PlanEditing {
    static func price(from text: String) -> Decimal? {
        // Currency symbols, grouping commas and stray spaces are typed out of
        // habit and can be dropped. A minus sign is not: silently stripping it
        // would turn "-20" into a charge the user never entered.
        let stripped = text.filter {
            !$0.isCurrencySymbol && $0 != "," && !$0.isWhitespace
        }
        guard !stripped.isEmpty,
              stripped.allSatisfy({ $0.isNumber || $0 == "." }),
              let value = Decimal(string: stripped), value >= 0 else {
            return nil
        }
        return value
    }

    /// Round-trips through the field: an unknown price is an empty field, not
    /// a zero.
    static func priceText(_ price: Decimal?) -> String {
        guard let price else { return "" }
        return NSDecimalNumber(decimal: price).stringValue
    }

    static func updating(_ plan: SubscriptionPlan?,
                         planName: String) -> SubscriptionPlan? {
        let trimmed = planName.trimmingCharacters(in: .whitespacesAndNewlines)
        return SubscriptionPlan(name: trimmed.isEmpty ? nil : trimmed,
                                monthlyCost: plan?.monthlyCost,
                                currency: plan?.currency,
                                renewalDate: plan?.renewalDate)
    }

    /// The renewal date is the user's to state or clear; it is never inferred.
    static func updating(_ plan: SubscriptionPlan?,
                         renewalDate: Date?) -> SubscriptionPlan? {
        SubscriptionPlan(name: plan?.name, monthlyCost: plan?.monthlyCost,
                         currency: plan?.currency, renewalDate: renewalDate)
    }

    /// An empty field clears the price deliberately; anything unparseable is
    /// ignored so a typo cannot wipe a real figure.
    static func updating(_ plan: SubscriptionPlan?,
                         priceText: String) -> SubscriptionPlan? {
        let trimmed = priceText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return SubscriptionPlan(name: plan?.name, monthlyCost: nil,
                                    currency: plan?.currency,
                                    renewalDate: plan?.renewalDate)
        }
        guard let value = price(from: trimmed) else { return plan }
        // Record the currency alongside the figure rather than leaving it to
        // be guessed later. A currency the user already has is left alone.
        return SubscriptionPlan(name: plan?.name, monthlyCost: value,
                                currency: plan?.currency
                                    ?? SubscriptionPlan.defaultCurrency,
                                renewalDate: plan?.renewalDate)
    }
}

/// What the Updates pane says under the version.
enum UpdateStatusText: Sendable {
    case idle
    case checking

    var text: String {
        switch self {
        case .idle: "Up to date"
        case .checking: "Checking…"
        }
    }

    var tint: RGB {
        switch self {
        case .idle: Palette.ok
        case .checking: Palette.tertiary
        }
    }
}

// MARK: - Controls

/// The pill switch from the prototype.
///
/// Built as a `ToggleStyle` rather than a tapped `HStack` so it stays a real
/// `Toggle`: VoiceOver must still announce it as a switch, and the keyboard
/// must still be able to flip it.
struct QuotaToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                configuration.label
                    .frame(maxWidth: .infinity, alignment: .leading)
                track(isOn: configuration.isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func track(isOn: Bool) -> some View {
        Capsule()
            .fill(isOn ? Palette.ok.color : Color.white.opacity(0.14))
            .frame(width: 38, height: 22)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(.white)
                    .frame(width: 18, height: 18)
                    .padding(2)
            }
            .animation(.easeInOut(duration: 0.15), value: isOn)
    }
}

/// A settings group: hairline-separated rows on one rounded surface.
struct SettingsGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Color.white.opacity(Palette.groupFill),
                        in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.white.opacity(Palette.cardStroke),
                                  lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

/// One row inside a `SettingsGroup`, with the divider that follows it.
struct SettingsRow<Content: View>: View {
    var showsDivider = true
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
                .padding(.vertical, 11)
                .padding(.horizontal, 14)
            if showsDivider {
                Rectangle()
                    .fill(Color.white.opacity(Palette.hairline))
                    .frame(height: 1)
            }
        }
    }
}

/// The prototype's segmented control. A real `Picker` would bring the system's
/// own chrome, which is the one thing this window is not using.
struct SettingsSegmented<Value: Hashable>: View {
    let options: [(value: Value, label: String)]
    @Binding var selection: Value
    var accessibilityLabel: String

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.value) { option in
                let isSelected = selection == option.value
                Button { selection = option.value } label: {
                    Text(option.label)
                        .font(.system(size: 11,
                                      weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected
                                         ? Palette.foreground.color
                                         : Palette.tertiary.color)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 10)
                        .background(isSelected
                                    ? Color.white.opacity(0.16) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(accessibilityLabel): \(option.label)")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(Color.white.opacity(0.07),
                    in: RoundedRectangle(cornerRadius: 7))
    }
}

/// A text field styled as the prototype's inset pill, used for plan and price.
struct SettingsField: View {
    let title: String
    @Binding var text: String
    var minWidth: CGFloat = 72
    var alignment: TextAlignment = .leading
    var isNumeric = false

    var body: some View {
        TextField(title, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .monospacedDigit(isNumeric)
            .multilineTextAlignment(alignment)
            .foregroundStyle(Palette.secondary.color)
            .padding(.vertical, 4)
            .padding(.horizontal, 10)
            .frame(minWidth: minWidth)
            .background(Color.white.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            }
            .accessibilityLabel(title)
    }
}

private extension View {
    /// `monospacedDigit()` is unconditional; plan names should not get it.
    @ViewBuilder func monospacedDigit(_ enabled: Bool) -> some View {
        if enabled { self.monospacedDigit() } else { self }
    }
}
