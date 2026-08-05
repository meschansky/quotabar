import SwiftUI

/// Preferences as a paned window, matching the rest of the redesign rather
/// than the stock grouped form it replaces.
struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    var onCheckForUpdates: () -> Void = {}
    /// Called after the evidence toggle changes, so the caller can refresh the
    /// context data immediately rather than leaving it stale until relaunch.
    var onEvidenceToggleChanged: (Bool) -> Void = { _ in }
    /// Continuity Mode opt-in — separate from Context Ledger evidence.
    var onContinuityToggleChanged: (Bool) -> Void = { _ in }
    /// Activity Breakdown opt-in — its own consent, separate from both of the
    /// above. Enabling it scans; disabling it deletes the stored aggregates.
    var onActivityBreakdownToggleChanged: (Bool) -> Void = { _ in }
    /// Deletes stored activity aggregates without revoking consent. Routed to
    /// the environment: SwiftUI never touches SQL.
    var onDeleteActivityHistory: () -> Void = {}
    /// Adaptive Spike Guard opt-in — its own consent again, independent of
    /// Activity Breakdown in both directions.
    var onSpikeGuardToggleChanged: (Bool) -> Void = { _ in }
    /// Deletes stored spike events without revoking consent.
    var onClearSpikeGuardHistory: () -> Void = {}
    /// Detection results, so the Providers pane can say what each CLI is doing.
    var connectionStates: [ProviderID: ConnectionState] = [:]

    @State private var pane: SettingsPane

    @State private var refreshInterval: TimeInterval = 300
    @State private var alertsEnabled = false
    @State private var alertThreshold: Double = 85
    @State private var forecastAlerts = true
    @State private var providerAlerts: [ProviderID: Bool] = [:]
    @State private var menuBarMode: MenuBarDisplayMode = .iconAndPercent
    @State private var geminiDailyCap = ""
    @State private var launchAtLogin = false
    @State private var automaticUpdates = true
    @State private var evidenceEnabled = false
    @State private var activityBreakdownEnabled = false
    @State private var spikeGuardEnabled = false
    @State private var continuityEnabled = false
    @State private var continuityAlertsEnabled = true
    @State private var planNames: [ProviderID: String] = [:]
    @State private var planPrices: [ProviderID: String] = [:]
    @State private var renewalDates: [ProviderID: Date] = [:]
    @State private var hasRenewal: [ProviderID: Bool] = [:]
    @State private var updateStatus: UpdateStatusText = .idle

    var visibleProviders: [ProviderID] {
        settings.hasInitializedProviderSelection
            ? ProviderCatalog.ordered(settings.enabledProviderIDs)
            : ProviderCatalog.usageSupportedIDs
    }

    init(settings: SettingsStore,
         onCheckForUpdates: @escaping () -> Void = {},
         onEvidenceToggleChanged: @escaping (Bool) -> Void = { _ in },
         onContinuityToggleChanged: @escaping (Bool) -> Void = { _ in },
         onActivityBreakdownToggleChanged: @escaping (Bool) -> Void = { _ in },
         onDeleteActivityHistory: @escaping () -> Void = {},
         onSpikeGuardToggleChanged: @escaping (Bool) -> Void = { _ in },
         onClearSpikeGuardHistory: @escaping () -> Void = {},
         connectionStates: [ProviderID: ConnectionState] = [:],
         initialPane: SettingsPane = .default) {
        self.settings = settings
        self.onCheckForUpdates = onCheckForUpdates
        self.onEvidenceToggleChanged = onEvidenceToggleChanged
        self.onContinuityToggleChanged = onContinuityToggleChanged
        self.onActivityBreakdownToggleChanged = onActivityBreakdownToggleChanged
        self.onDeleteActivityHistory = onDeleteActivityHistory
        self.onSpikeGuardToggleChanged = onSpikeGuardToggleChanged
        self.onClearSpikeGuardHistory = onClearSpikeGuardHistory
        self.connectionStates = connectionStates
        _pane = State(initialValue: initialPane)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(Color.white.opacity(Palette.cardStroke))
                .frame(width: 1)
            ScrollView {
                content
                    .padding(.vertical, 20)
                    .padding(.horizontal, 22)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: 680, height: 520)
        .background(Palette.windowChrome.color)
        .preferredColorScheme(.dark)
        .onAppear(perform: load)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(SettingsPane.allCases) { option in
                paneButton(option)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 14)
        .frame(width: 186)
        .background(Color.white.opacity(Palette.railFill))
    }

    private func paneButton(_ option: SettingsPane) -> some View {
        let isSelected = pane == option
        return Button { pane = option } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(option.tileColour.color)
                    Text(option.glyph)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 20, height: 20)
                Text(option.title)
                    .font(.system(size: 13,
                                  weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(Palette.foreground.color)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 9)
            .background(isSelected ? Color.white.opacity(0.08) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.bottom, 2)
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: - Panes

    @ViewBuilder
    private var content: some View {
        switch pane {
        case .general: generalPane
        case .alerts: alertsPane
        case .providers: providersPane
        case .context: contextPane
        case .activity: activityPane
        case .continuity: continuityPane
        case .updates: updatesPane
        }
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(Palette.foreground.color)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Palette.foreground.color)
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Palette.faint.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: General

    private var generalPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("General")
            SettingsGroup {
                SettingsRow {
                    HStack {
                        label("Refresh every")
                        Spacer(minLength: 12)
                        Picker("Refresh every", selection: $refreshInterval) {
                            ForEach(SettingsStore.allowedRefreshIntervals,
                                    id: \.self) { interval in
                                Text(refreshLabel(for: interval)).tag(interval)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                        .onChange(of: refreshInterval) { newValue in
                            settings.refreshInterval = newValue
                        }
                    }
                }
                SettingsRow {
                    Toggle(isOn: $launchAtLogin) { label("Open at login") }
                        .toggleStyle(QuotaToggleStyle())
                        .onChange(of: launchAtLogin) { newValue in
                            settings.launchAtLogin = newValue
                        }
                }
                SettingsRow(showsDivider: false) {
                    HStack {
                        label("Menu bar shows")
                        Spacer(minLength: 12)
                        SettingsSegmented(
                            options: [(MenuBarDisplayMode.iconAndPercent,
                                       "Icon + %"),
                                      (.icon, "Icon"), (.percent, "%")],
                            selection: $menuBarMode,
                            accessibilityLabel: "Menu bar shows")
                        .onChange(of: menuBarMode) { newValue in
                            settings.menuBarDisplayMode = newValue
                        }
                    }
                }
            }
            footnote("The menu-bar item always shows the worst window across "
                     + "providers.")
        }
    }

    // MARK: Alerts

    private var alertsPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Alerts")
            SettingsGroup {
                SettingsRow {
                    Toggle(isOn: $alertsEnabled) {
                        label("Warn me before I run out")
                    }
                    .toggleStyle(QuotaToggleStyle())
                    .onChange(of: alertsEnabled) { newValue in
                        settings.alertsEnabled = newValue
                    }
                }
                SettingsRow {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            label("Alert threshold")
                            Spacer(minLength: 12)
                            Text("\(Int(alertThreshold))%")
                                .font(.system(size: 12, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Palette.accent.color)
                        }
                        Slider(value: $alertThreshold,
                               in: SettingsStore.alertThresholdRange,
                               step: SettingsStore.alertThresholdStep)
                            .tint(Palette.accent.color)
                            .disabled(!alertsEnabled)
                            .accessibilityLabel("Alert threshold")
                            .accessibilityValue("\(Int(alertThreshold)) percent")
                            .onChange(of: alertThreshold) { newValue in
                                settings.alertThreshold = newValue
                            }
                    }
                }
                SettingsRow(showsDivider: false) {
                    Toggle(isOn: $forecastAlerts) {
                        VStack(alignment: .leading, spacing: 1) {
                            label("Forecast alerts")
                            footnote("Warn when the burn rate will empty a "
                                     + "window before it resets")
                        }
                    }
                    .toggleStyle(QuotaToggleStyle())
                    .disabled(!alertsEnabled)
                    .onChange(of: forecastAlerts) { newValue in
                        settings.forecastAlertsEnabled = newValue
                    }
                }
            }

            Text("Per provider")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.tertiary.color)

            SettingsGroup {
                ForEach(Array(visibleProviders.enumerated()), id: \.element) {
                    index, provider in
                    SettingsRow(showsDivider: index < visibleProviders.count - 1) {
                        Toggle(isOn: binding(for: provider)) {
                            HStack(spacing: 9) {
                                ProviderMark(provider: provider, size: 18,
                                             isSelected: true, cornerRadius: 5)
                                label(provider.displayName)
                            }
                        }
                        .toggleStyle(QuotaToggleStyle())
                        .disabled(!alertsEnabled)
                        .accessibilityLabel("\(provider.displayName) alerts")
                    }
                }
            }
        }
    }

    private func binding(for provider: ProviderID) -> Binding<Bool> {
        Binding(get: { providerAlerts[provider] ?? true },
                set: { newValue in
                    providerAlerts[provider] = newValue
                    settings.setAlertsEnabled(newValue, for: provider)
                })
    }

    // MARK: Providers

    private var providersPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Providers")
            footnote("Plans and prices power the subscription report. Nothing "
                     + "is fetched or guessed.")
                .padding(.top, -8)

            ForEach(visibleProviders, id: \.self) { provider in
                providerCard(provider)
            }

            if visibleProviders.isEmpty {
                footnote("No providers are enabled. Use Manage providers in the dashboard to add one.")
            }

            footnote("Gemini publishes no quota, so its daily cap is your own "
                     + "plan's limit and every Gemini number is an estimate.")
        }
    }

    private func providerCard(_ provider: ProviderID) -> some View {
        let state = connectionStates[provider]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ProviderMark(provider: provider, size: 22, isSelected: true,
                             cornerRadius: 6)
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.foreground.color)
                    Text(ProviderConnectionLabel.text(provider, state: state))
                        .font(.system(size: 10.5))
                        .foregroundStyle(
                            ProviderConnectionLabel.tint(provider, state: state)
                                .color)
                }
                Spacer(minLength: 8)
                SettingsField(title: "Plan",
                              text: planNameBinding(provider))
                SettingsField(title: "Price",
                              text: planPriceBinding(provider),
                              minWidth: 64, alignment: .trailing,
                              isNumeric: true)
            }

            HStack(spacing: 10) {
                Toggle(isOn: renewalToggle(provider)) {
                    Text("Renews on a date I know")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.tertiary.color)
                }
                .toggleStyle(QuotaToggleStyle())
                .accessibilityLabel("\(provider.displayName) renewal date known")
            }
            if hasRenewal[provider] == true {
                DatePicker("Renews on", selection: renewalBinding(provider),
                           displayedComponents: .date)
                    .datePickerStyle(.compact)
                    .font(.system(size: 12))
                    .accessibilityLabel("\(provider.displayName) renewal date")
            }

            // Gemini's denominator has no home in the prototype, but dropping
            // it would leave every Gemini percentage without a divisor.
            if provider == .gemini {
                HStack(spacing: 10) {
                    Text("Daily cap")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.tertiary.color)
                    Spacer(minLength: 8)
                    SettingsField(title: "Daily cap", text: $geminiDailyCap,
                                  minWidth: 64, alignment: .trailing,
                                  isNumeric: true)
                        .onChange(of: geminiDailyCap) { newValue in
                            if let cap = Int(newValue), cap > 0 {
                                settings.geminiDailyCap = cap
                            }
                        }
                }
            }
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(Palette.groupFill),
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.white.opacity(Palette.cardStroke),
                              lineWidth: 1)
        }
    }

    private func renewalToggle(_ provider: ProviderID) -> Binding<Bool> {
        Binding(get: { hasRenewal[provider] ?? false },
                set: { isOn in
                    hasRenewal[provider] = isOn
                    let date = renewalDates[provider] ?? Date()
                    settings.plans[provider] = PlanEditing.updating(
                        settings.plans[provider],
                        renewalDate: isOn ? date : nil)
                })
    }

    private func renewalBinding(_ provider: ProviderID) -> Binding<Date> {
        Binding(get: { renewalDates[provider] ?? Date() },
                set: { date in
                    renewalDates[provider] = date
                    settings.plans[provider] = PlanEditing.updating(
                        settings.plans[provider], renewalDate: date)
                })
    }

    private func planNameBinding(_ provider: ProviderID) -> Binding<String> {
        Binding(get: { planNames[provider] ?? "" },
                set: { newValue in
                    planNames[provider] = newValue
                    settings.plans[provider] = PlanEditing.updating(
                        settings.plans[provider], planName: newValue)
                })
    }

    private func planPriceBinding(_ provider: ProviderID) -> Binding<String> {
        Binding(get: { planPrices[provider] ?? "" },
                set: { newValue in
                    planPrices[provider] = newValue
                    settings.plans[provider] = PlanEditing.updating(
                        settings.plans[provider], priceText: newValue)
                })
    }

    // MARK: Context

    private var contextPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Context")
            SettingsGroup {
                SettingsRow(showsDivider: false) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            label("Detect unused MCP servers")
                            Text("""
                                Reads your Claude Code session logs to see which \
                                tools you actually call. Only tool names, \
                                timestamps and token totals are kept — message \
                                text never leaves that step, and nothing is \
                                included in a support export.
                                """)
                                .font(.system(size: 11))
                                .lineSpacing(3)
                                .foregroundStyle(Palette.faint.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Toggle("Detect unused MCP servers", isOn: $evidenceEnabled)
                            .labelsHidden()
                            .toggleStyle(QuotaToggleStyle())
                            .fixedSize()
                            .onChange(of: evidenceEnabled) { newValue in
                                onEvidenceToggleChanged(newValue)
                            }
                    }
                }
            }
        }
    }

    // MARK: Activity

    /// Stated in one place so the documentation test and the pane cannot drift
    /// apart. Every claim here is one the implementation actually keeps.
    static let activityPaneCopy = """
        Estimates what your Claude and Codex quota was used for. QuotaBar reads \
        recent user messages, message timestamps, tool names and token totals \
        from ~/.claude/projects and ~/.codex/sessions, and classifies them on \
        this Mac. Conversation text is never stored or sent — only aggregate \
        category percentages, kept for up to 14 days. Grok and Gemini have no \
        local evidence QuotaBar trusts, so their usage stays Unclassified.
        """

    private var activityPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Activity")
            SettingsGroup {
                SettingsRow(showsDivider: activityBreakdownEnabled) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            label("Estimate what quota was used for")
                            Text(Self.activityPaneCopy)
                                .font(.system(size: 11))
                                .lineSpacing(3)
                                .foregroundStyle(Palette.faint.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Toggle("Estimate what quota was used for",
                               isOn: $activityBreakdownEnabled)
                            .labelsHidden()
                            .toggleStyle(QuotaToggleStyle())
                            .fixedSize()
                            .accessibilityIdentifier("settings-activity-enabled")
                            .onChange(of: activityBreakdownEnabled) { newValue in
                                onActivityBreakdownToggleChanged(newValue)
                            }
                    }
                }
                if activityBreakdownEnabled {
                    SettingsRow(showsDivider: false) {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                label("Delete activity history")
                                Text("Removes every stored category aggregate. "
                                     + "Usage history and forecasts are untouched.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Palette.faint.color)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            Button("Delete", action: onDeleteActivityHistory)
                                .controlSize(.small)
                                .accessibilityIdentifier("settings-activity-delete")
                                .accessibilityLabel("Delete activity history")
                        }
                    }
                }
            }
            spikeGuardGroup
        }
    }

    /// Its own consent, in its own group: enabling Activity Breakdown must not
    /// read as enabling this, and neither one's delete touches the other's rows.
    static let spikeGuardCopy = """
        Warn when Claude or Codex uses quota much faster than your normal pace. \
        The comparison is against your own history, never a fixed threshold. \
        Project names are used only in memory to explain likely contributors — \
        only the aggregate event (rates, a multiple, your answer) is stored, for \
        up to 14 days. Grok and Gemini are never watched.
        """

    private var spikeGuardGroup: some View {
        SettingsGroup {
            SettingsRow(showsDivider: spikeGuardEnabled) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        label("Adaptive Spike Guard")
                        Text(Self.spikeGuardCopy)
                            .font(.system(size: 11))
                            .lineSpacing(3)
                            .foregroundStyle(Palette.faint.color)
                            .fixedSize(horizontal: false, vertical: true)
                        if spikeGuardEnabled, !alertsEnabled {
                            Text("Alerts are off, so a spike will only show in "
                                 + "the app.")
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.watch.color)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("settings-spike-alerts-off")
                        }
                    }
                    Toggle("Adaptive Spike Guard", isOn: $spikeGuardEnabled)
                        .labelsHidden()
                        .toggleStyle(QuotaToggleStyle())
                        .fixedSize()
                        .accessibilityIdentifier("settings-spike-enabled")
                        .onChange(of: spikeGuardEnabled) { newValue in
                            onSpikeGuardToggleChanged(newValue)
                        }
                }
            }
            if spikeGuardEnabled {
                SettingsRow(showsDivider: false) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            label("Clear Spike Guard history")
                            Text("Removes every stored spike event. Usage "
                                 + "history, forecasts and activity rows are "
                                 + "untouched.")
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.faint.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Button("Clear", action: onClearSpikeGuardHistory)
                            .controlSize(.small)
                            .accessibilityIdentifier("settings-spike-clear")
                            .accessibilityLabel("Clear Spike Guard history")
                    }
                }
            }
        }
    }

    // MARK: Continuity

    private var continuityPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Continuity")
            SettingsGroup {
                SettingsRow {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            label("Read recent session text for handoffs")
                            Text("""
                                When enabled, QuotaBar may read the latest Claude Code and Codex messages so you can preview and copy a handoff. Text is held in memory, never stored, and never sent.
                                """)
                                .font(.system(size: 11))
                                .lineSpacing(3)
                                .foregroundStyle(Palette.faint.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Toggle("Read recent session text for handoffs",
                               isOn: $continuityEnabled)
                            .labelsHidden()
                            .toggleStyle(QuotaToggleStyle())
                            .fixedSize()
                            .accessibilityIdentifier("settings-continuity-enabled")
                            .onChange(of: continuityEnabled) { newValue in
                                onContinuityToggleChanged(newValue)
                            }
                    }
                }
                SettingsRow(showsDivider: false) {
                    Toggle(isOn: $continuityAlertsEnabled) {
                        label("Warn when a handoff can prevent blocking")
                    }
                    .toggleStyle(QuotaToggleStyle())
                    .disabled(!continuityEnabled || !alertsEnabled)
                    .accessibilityIdentifier("settings-continuity-alerts")
                    .onChange(of: continuityAlertsEnabled) { newValue in
                        settings.continuityAlertsEnabled = newValue
                    }
                }
            }
            footnote("The proactive warning stays off while Continuity Mode or global alerts are disabled.")
        }
    }

    // MARK: Updates

    private var updatesPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Updates")
            SettingsGroup {
                SettingsRow {
                    Toggle(isOn: $automaticUpdates) {
                        label("Check for updates automatically")
                    }
                    .toggleStyle(QuotaToggleStyle())
                    .onChange(of: automaticUpdates) { newValue in
                        settings.automaticUpdates = newValue
                    }
                }
                SettingsRow(showsDivider: false) {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            label(AppIdentity.versionText())
                            Text(updateStatus.text)
                                .font(.system(size: 11))
                                .foregroundStyle(updateStatus.tint.color)
                        }
                        Spacer(minLength: 12)
                        Button {
                            updateStatus = .checking
                            onCheckForUpdates()
                        } label: {
                            Text("Check Now")
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.foreground.color)
                                .padding(.vertical, 4)
                                .padding(.horizontal, 12)
                                .background(Color.white.opacity(0.09),
                                            in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Check for updates now")
                    }
                }
            }
        }
    }

    // MARK: - Loading

    private func load() {
        refreshInterval = settings.refreshInterval
        alertsEnabled = settings.alertsEnabled
        alertThreshold = min(max(settings.alertThreshold,
                                 SettingsStore.alertThresholdRange.lowerBound),
                             SettingsStore.alertThresholdRange.upperBound)
        forecastAlerts = settings.forecastAlertsEnabled
        menuBarMode = settings.menuBarDisplayMode
        geminiDailyCap = "\(settings.geminiDailyCap)"
        launchAtLogin = settings.launchAtLogin
        automaticUpdates = settings.automaticUpdates
        evidenceEnabled = settings.sessionEvidenceEnabled
        activityBreakdownEnabled = settings.activityBreakdownEnabled
        spikeGuardEnabled = settings.spikeGuardEnabled
        continuityEnabled = settings.continuityEnabled
        continuityAlertsEnabled = settings.continuityAlertsEnabled

        var alerts: [ProviderID: Bool] = [:]
        var names: [ProviderID: String] = [:]
        var prices: [ProviderID: String] = [:]
        for provider in ProviderCatalog.usageSupportedIDs {
            alerts[provider] = settings.alertsEnabled(for: provider)
            names[provider] = settings.plans[provider]?.name ?? ""
            prices[provider] = PlanEditing.priceText(
                settings.plans[provider]?.monthlyCost)
            if let renewal = settings.plans[provider]?.renewalDate {
                renewalDates[provider] = renewal
                hasRenewal[provider] = true
            }
        }
        providerAlerts = alerts
        planNames = names
        planPrices = prices
    }

    private func refreshLabel(for interval: TimeInterval) -> String {
        let minutes = Int(interval / 60)
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }
}
