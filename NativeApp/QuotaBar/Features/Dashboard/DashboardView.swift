import SwiftUI

/// Split-view dashboard: a navigation rail, and the selected page beside it.
struct DashboardView: View {
    let presentation: MenuBarPresentation
    let report: SubscriptionReportPresentation
    var subscriptionValue: SubscriptionValuePresentation?
    let context: ContextPresentation
    let overview: OverviewPresentation
    let now: Date
    /// The planner simulates against live readings, so it needs the snapshots
    /// and learned rates rather than a pre-derived presentation.
    var snapshots: [UsageSnapshot] = []
    var advisor = AdvisorSummary()
    var todayPlan: TodayPlanPresentation?
    var currentGoalHours: Double = DailyGoalLimits.fallbackHours
    var onAdjustGoal: (Double) -> Void = { _ in }
    var isRefreshing = false
    var lastRefresh: Date?
    var discoveryStates: [ProviderID: ProviderDiscoveryState] = [:]
    var enabledProviders: Set<ProviderID> = Set(ProviderCatalog.usageSupportedIDs)
    var primaryProvider: ProviderID?
    var onSetProviderEnabled: (ProviderID, Bool) -> Void = { _, _ in }
    var onSetPrimaryProvider: (ProviderID) -> Void = { _ in }
    var onCheckProvidersAgain: () -> Void = {}
    var seriesProvider: (ProviderID) -> HistorySeries = { _ in
        HistorySeries(samples: [])
    }
    /// Continuity Mode page inputs — optional so existing call sites compile.
    var continuityPresentation = ContinuityPresentation.make(
        state: .disabled, draft: nil, preview: nil, now: Date())
    var continuityDraft: HandoffDraft?
    var continuityPreview: HandoffPack?
    var continuityEvidence: WorkspaceEvidence?
    var continuitySelectedSessionID: String?
    var continuityIsPreparing = false
    var onContinuityEnable: () -> Void = {}
    var onContinuityRefresh: () -> Void = {}
    var onContinuitySelectSession: (String) -> Void = { _ in }
    var onContinuitySelectTarget: (ProviderID) -> Void = { _ in }
    var onContinuityPrepare: () -> Void = {}
    var onContinuityUpdateDraft: (HandoffDraft) -> Void = { _ in }
    var onContinuityDismissPreview: () -> Void = {}
    var onContinuityCopyHandoff: () -> Void = {}
    var onContinuityCopyCommand: () -> Void = {}
    var onContinuityOpenTerminal: () -> Void = {}
    var onContinuityPrepareReturn: (String) -> Void = { _ in }
    var onContinuityConfirmRelaySession: (String, String) -> Void = { _, _ in }
    var onContinuityRejectRelaySession: (String, String) -> Void = { _, _ in }
    var onContinuityCompleteRelay: (String) -> Void = { _ in }
    var onContinuityStopTrackingRelay: (String) -> Void = { _ in }
    /// Injected like `seriesProvider`: the dashboard asks for a provider's
    /// current breakdown rather than computing one.
    var activityProvider: (ProviderID) -> ActivityBreakdownPresentation? = { _ in nil }
    var onEnableActivity: () -> Void = {}
    var onSelectActivityWindow: (ProviderID, String) -> Void = { _, _ in }
    /// Injected the same way: nil means Spike Guard has nothing to show for
    /// that provider, and the page draws no card.
    var spikeGuardProvider: (ProviderID) -> SpikeGuardPresentation? = { _ in nil }
    var onSpikeGuardAction: (ProviderID, SpikeGuardUserAction) -> Void = { _, _ in }
    var onSpikeGuardCopy: (ProviderID) -> Void = { _ in }

    /// Injected by AppEnvironment so the menu-bar Continuity card can open
    /// this page. Tests may pass a plain value via the `selection:` parameter.
    private var externalSelection: Binding<DashboardSelection>?
    @State private var localSelection: DashboardSelection
    @State private var isManagingProviders = false

    /// Current page. Readable by tests; writes go through the active binding.
    var selection: DashboardSelection {
        externalSelection?.wrappedValue ?? localSelection
    }

    private var selectionBinding: Binding<DashboardSelection> {
        if let externalSelection { return externalSelection }
        return $localSelection
    }

    init(presentation: MenuBarPresentation,
         report: SubscriptionReportPresentation,
         subscriptionValue: SubscriptionValuePresentation? = nil,
         context: ContextPresentation,
         overview: OverviewPresentation,
         now: Date,
         snapshots: [UsageSnapshot] = [],
         advisor: AdvisorSummary = AdvisorSummary(),
         todayPlan: TodayPlanPresentation? = nil,
         currentGoalHours: Double = DailyGoalLimits.fallbackHours,
         onAdjustGoal: @escaping (Double) -> Void = { _ in },
         isRefreshing: Bool = false,
         lastRefresh: Date? = nil,
         discoveryStates: [ProviderID: ProviderDiscoveryState] = [:],
         enabledProviders: Set<ProviderID> = Set(ProviderCatalog.usageSupportedIDs),
         primaryProvider: ProviderID? = nil,
         onSetProviderEnabled: @escaping (ProviderID, Bool) -> Void = { _, _ in },
         onSetPrimaryProvider: @escaping (ProviderID) -> Void = { _ in },
         onCheckProvidersAgain: @escaping () -> Void = {},
         selection: DashboardSelection = .default,
         selectionBinding external: Binding<DashboardSelection>? = nil,
         seriesProvider: @escaping (ProviderID) -> HistorySeries = { _ in
             HistorySeries(samples: [])
         },
         continuityPresentation: ContinuityPresentation = ContinuityPresentation.make(
            state: .disabled, draft: nil, preview: nil, now: Date()),
         continuityDraft: HandoffDraft? = nil,
         continuityPreview: HandoffPack? = nil,
         continuityEvidence: WorkspaceEvidence? = nil,
         continuitySelectedSessionID: String? = nil,
         continuityIsPreparing: Bool = false,
         onContinuityEnable: @escaping () -> Void = {},
         onContinuityRefresh: @escaping () -> Void = {},
         onContinuitySelectSession: @escaping (String) -> Void = { _ in },
         onContinuitySelectTarget: @escaping (ProviderID) -> Void = { _ in },
         onContinuityPrepare: @escaping () -> Void = {},
         onContinuityUpdateDraft: @escaping (HandoffDraft) -> Void = { _ in },
         onContinuityDismissPreview: @escaping () -> Void = {},
         onContinuityCopyHandoff: @escaping () -> Void = {},
         onContinuityCopyCommand: @escaping () -> Void = {},
         onContinuityOpenTerminal: @escaping () -> Void = {},
         onContinuityPrepareReturn: @escaping (String) -> Void = { _ in },
         onContinuityConfirmRelaySession: @escaping (String, String) -> Void = { _, _ in },
         onContinuityRejectRelaySession: @escaping (String, String) -> Void = { _, _ in },
         onContinuityCompleteRelay: @escaping (String) -> Void = { _ in },
         onContinuityStopTrackingRelay: @escaping (String) -> Void = { _ in },
         activityProvider: @escaping (ProviderID) -> ActivityBreakdownPresentation?
             = { _ in nil },
         onEnableActivity: @escaping () -> Void = {},
         onSelectActivityWindow: @escaping (ProviderID, String) -> Void
             = { _, _ in },
         spikeGuardProvider: @escaping (ProviderID) -> SpikeGuardPresentation?
             = { _ in nil },
         onSpikeGuardAction: @escaping (ProviderID, SpikeGuardUserAction) -> Void
             = { _, _ in },
         onSpikeGuardCopy: @escaping (ProviderID) -> Void = { _ in }) {
        self.presentation = presentation
        self.report = report
        self.subscriptionValue = subscriptionValue
        self.context = context
        self.overview = overview
        self.now = now
        self.snapshots = snapshots
        self.advisor = advisor
        self.todayPlan = todayPlan
        self.currentGoalHours = currentGoalHours
        self.onAdjustGoal = onAdjustGoal
        self.isRefreshing = isRefreshing
        self.lastRefresh = lastRefresh
        self.discoveryStates = discoveryStates
        self.enabledProviders = enabledProviders
        self.primaryProvider = primaryProvider
        self.onSetProviderEnabled = onSetProviderEnabled
        self.onSetPrimaryProvider = onSetPrimaryProvider
        self.onCheckProvidersAgain = onCheckProvidersAgain
        self.seriesProvider = seriesProvider
        self.continuityPresentation = continuityPresentation
        self.continuityDraft = continuityDraft
        self.continuityPreview = continuityPreview
        self.continuityEvidence = continuityEvidence
        self.continuitySelectedSessionID = continuitySelectedSessionID
        self.continuityIsPreparing = continuityIsPreparing
        self.onContinuityEnable = onContinuityEnable
        self.onContinuityRefresh = onContinuityRefresh
        self.onContinuitySelectSession = onContinuitySelectSession
        self.onContinuitySelectTarget = onContinuitySelectTarget
        self.onContinuityPrepare = onContinuityPrepare
        self.onContinuityUpdateDraft = onContinuityUpdateDraft
        self.onContinuityDismissPreview = onContinuityDismissPreview
        self.onContinuityCopyHandoff = onContinuityCopyHandoff
        self.onContinuityCopyCommand = onContinuityCopyCommand
        self.onContinuityOpenTerminal = onContinuityOpenTerminal
        self.onContinuityPrepareReturn = onContinuityPrepareReturn
        self.onContinuityConfirmRelaySession = onContinuityConfirmRelaySession
        self.onContinuityRejectRelaySession = onContinuityRejectRelaySession
        self.onContinuityCompleteRelay = onContinuityCompleteRelay
        self.onContinuityStopTrackingRelay = onContinuityStopTrackingRelay
        self.activityProvider = activityProvider
        self.onEnableActivity = onEnableActivity
        self.onSelectActivityWindow = onSelectActivityWindow
        self.spikeGuardProvider = spikeGuardProvider
        self.onSpikeGuardAction = onSpikeGuardAction
        self.onSpikeGuardCopy = onSpikeGuardCopy
        self.externalSelection = external
        _localSelection = State(initialValue: external?.wrappedValue ?? selection)
    }

    var body: some View {
        HStack(spacing: 0) {
            rail
            Rectangle()
                .fill(Color.white.opacity(Palette.cardStroke))
                .frame(width: 1)
            detailContent
        }
        .frame(minWidth: 960, minHeight: 600)
        .background(Palette.background.color)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $isManagingProviders) {
            ProviderManagerView(
                discoveryStates: discoveryStates,
                enabledProviders: enabledProviders,
                primaryProvider: primaryProvider,
                onSetEnabled: onSetProviderEnabled,
                onSetPrimary: onSetPrimaryProvider,
                onCheckAgain: onCheckProvidersAgain,
                onDone: { isManagingProviders = false })
        }
        .onChange(of: enabledProviders) { providers in
            selectionBinding.wrappedValue = Self.selectionAfterProviderChange(
                current: selectionBinding.wrappedValue, enabledProviders: providers)
        }
    }

    static func selectionAfterProviderChange(
        current: DashboardSelection,
        enabledProviders: Set<ProviderID>
    ) -> DashboardSelection {
        guard case .provider(let provider) = current,
              !enabledProviders.contains(provider) else { return current }
        return .overview
    }

    // MARK: - Rail

    private var rail: some View {
        VStack(alignment: .leading, spacing: 0) {
            railHeader
            railRow(.overview, label: "Overview", glyph: .overview,
                    selectedFill: Palette.accent.color.opacity(0.14),
                    marksSelection: true)
            railRow(.planner, label: "Planner", glyph: .text("◷"),
                    selectedFill: Palette.accent.color.opacity(0.14),
                    marksSelection: true)
            railRow(.continuity, label: "Continuity", glyph: .text("⇄"),
                    selectedFill: Palette.accent.color.opacity(0.14),
                    marksSelection: true)

            sectionLabel("PROVIDERS")
            ForEach(presentation.rows) { row in
                railRow(.provider(row.provider), label: row.name,
                        glyph: .provider(row.provider),
                        trailing: row.worstPercentText,
                        trailingTint: row.worstTint,
                        accessibilityLabel: row.railAccessibilityLabel)
            }
            manageProvidersButton

            sectionLabel("INSIGHTS")
            railRow(.report, label: "Subscriptions", glyph: .text("$"))
            railRow(.context, label: "Context", glyph: .text("{}"))

            Spacer(minLength: 0)
            railFooter
        }
        .frame(width: 224)
        .background(Color.white.opacity(Palette.railFill))
    }

    private var manageProvidersButton: some View {
        Button { isManagingProviders = true } label: {
            HStack(spacing: 9) {
                Image(systemName: "plus.circle")
                    .frame(width: 20, height: 20)
                    .foregroundStyle(Palette.accent.color)
                Text("Manage providers")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.secondary.color)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .accessibilityLabel("Manage providers")
    }

    private var railHeader: some View {
        HStack(spacing: 9) {
            AppMark(size: 26, cornerRadius: 7)
            Text(AppIdentity.name)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
            Spacer(minLength: 4)
            if let badge = AppIdentity.versionBadge() {
                Text(badge)
                    .font(.system(size: 9, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Palette.faint.color)
                    .padding(.vertical, 1)
                    .padding(.horizontal, 5)
                    .overlay {
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                    }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .accessibilityElement(children: .combine)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .tracking(0.9)
            .foregroundStyle(Palette.faint.color)
            .padding(.top, 14)
            .padding(.horizontal, 18)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }

    private enum RailGlyph {
        case overview
        case text(String)
        case provider(ProviderID)
    }

    private func railRow(_ target: DashboardSelection,
                         label: String,
                         glyph: RailGlyph,
                         trailing: String? = nil,
                         trailingTint: RGB? = nil,
                         selectedFill: Color = Color.white.opacity(0.07),
                         marksSelection: Bool = false,
                         accessibilityLabel: String? = nil) -> some View {
        let isSelected = selectionBinding.wrappedValue == target
        return Button { selectionBinding.wrappedValue = target } label: {
            HStack(spacing: 9) {
                railGlyph(glyph, isSelected: isSelected && marksSelection)
                Text(label)
                    .font(.system(size: 13,
                                  weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(Palette.foreground.color)
                Spacer(minLength: 4)
                if let trailing {
                    Text(trailing)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle((trailingTint ?? Palette.tertiary).color)
                }
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
            .background(isSelected ? selectedFill : Color.clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay(alignment: .leading) {
                // A colour-blind-safe second cue for the selected page: the
                // filled pill alone is the only difference otherwise.
                if isSelected && marksSelection {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Palette.accent.color)
                        .frame(width: 2)
                        .padding(.vertical, 6)
                        .offset(x: -8)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.bottom, 2)
        .accessibilityLabel(accessibilityLabel ?? label)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    @ViewBuilder
    private func railGlyph(_ glyph: RailGlyph,
                           isSelected: Bool = false) -> some View {
        switch glyph {
        case .provider(let provider):
            ProviderMark(provider: provider, size: 20, isSelected: true,
                         cornerRadius: 6)
        case .text(let symbol):
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.white.opacity(0.08))
                Text(symbol)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isSelected ? Palette.accent.color
                                                : Palette.secondary.color)
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
        case .overview:
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.white.opacity(0.08))
                VStack(spacing: 2) {
                    ForEach(0..<2, id: \.self) { _ in
                        HStack(spacing: 2) {
                            ForEach(0..<2, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(isSelected ? Palette.accent.color
                                                     : Palette.secondary.color)
                            }
                        }
                    }
                }
                .padding(5)
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
        }
    }

    private var railFooter: some View {
        HStack(spacing: 8) {
            SettingsOpener {
                Text("Settings")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.tertiary.color)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open settings")
            Spacer(minLength: 4)
            Text(UsageCoordinator.refreshStatus(prefix: "Updated",
                                                isRefreshing: isRefreshing,
                                                lastRefresh: lastRefresh,
                                                now: now))
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(Palette.faint.color)
                .lineLimit(1)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 18)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(Palette.hairline))
                .frame(height: 1)
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detailContent: some View {
        switch selectionBinding.wrappedValue {
        case .overview:
            if presentation.rows.isEmpty {
                providerEmptyState
            } else {
                OverviewView(presentation: overview,
                             todayPlan: todayPlan,
                             currentGoalHours: currentGoalHours,
                             onSelectProvider: { selectionBinding.wrappedValue = .provider($0) },
                             onOpenReport: { selectionBinding.wrappedValue = .report },
                             onPlanTask: { selectionBinding.wrappedValue = .planner },
                             onAdjustGoal: onAdjustGoal,
                             seriesProvider: { seriesProvider($0).within(.day, now: now) })
            }
        case .planner:
            TaskPlannerView(snapshots: snapshots, advisor: advisor,
                            threshold: presentation.threshold, now: now)
        case .continuity:
            ContinuityView(
                presentation: continuityPresentation,
                draft: continuityDraft,
                preview: continuityPreview,
                workspaceEvidence: continuityEvidence,
                selectedSessionID: continuitySelectedSessionID,
                availableTargets: presentation.rows.map(\.provider),
                isPreparing: continuityIsPreparing,
                onEnable: onContinuityEnable,
                onRefresh: onContinuityRefresh,
                onSelectSession: onContinuitySelectSession,
                onSelectTarget: onContinuitySelectTarget,
                onPrepare: onContinuityPrepare,
                onUpdateDraft: onContinuityUpdateDraft,
                onDismissPreview: onContinuityDismissPreview,
                onCopyHandoff: onContinuityCopyHandoff,
                onCopyLaunchCommand: onContinuityCopyCommand,
                onOpenTerminal: onContinuityOpenTerminal,
                onPrepareReturn: onContinuityPrepareReturn,
                onConfirmRelaySession: onContinuityConfirmRelaySession,
                onRejectRelaySession: onContinuityRejectRelaySession,
                onCompleteRelay: onContinuityCompleteRelay,
                onStopTrackingRelay: onContinuityStopTrackingRelay)
        case .provider(let id):
            if let row = presentation.rows.first(where: { $0.provider == id }) {
                ProviderDetailView(row: row,
                                   now: now,
                                   isRefreshing: isRefreshing,
                                   lastRefresh: lastRefresh,
                                   series: seriesProvider(row.provider),
                                   activityPresentation: activityProvider(row.provider),
                                   onEnableActivity: onEnableActivity,
                                   onSelectActivityWindow: {
                                       onSelectActivityWindow(row.provider, $0)
                                   },
                                   spikeGuardPresentation:
                                       spikeGuardProvider(row.provider),
                                   onSpikeGuardAction: {
                                       onSpikeGuardAction(row.provider, $0)
                                   },
                                   onSpikeGuardCopy: {
                                       onSpikeGuardCopy(row.provider)
                                   })
            } else {
                placeholder("No data for this provider yet")
            }
        case .report:
            SubscriptionReportView(presentation: report, value: subscriptionValue)
        case .context:
            ContextOverviewView(presentation: context)
        }
    }

    private var providerEmptyState: some View {
        VStack(spacing: 12) {
            AppMark(size: 42, cornerRadius: 11)
            Text("Choose a provider to start tracking")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
            Text("QuotaBar will show current usage, reset timing, forecasts, and subscription guidance here.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.tertiary.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 390)
            Button("Add provider") { isManagingProviders = true }
                .buttonStyle(.borderedProminent)
                .tint(Palette.systemBlue.color)
                .accessibilityHint("Opens the provider catalog")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background.color)
    }

    private func placeholder(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Palette.tertiary.color)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .background(Palette.background.color)
    }
}

/// QuotaBar's own mark: the app icon itself, so the rail, onboarding and the
/// notification preview show the same thing as the Dock and Finder.
///
/// The teal tile this used to draw was a second, different logo — anything that
/// changes the icon now changes every surface with it.
struct AppMark: View {
    var size: CGFloat = 26
    /// Kept for the call sites; the icon carries its own corner shape.
    var cornerRadius: CGFloat = 7

    /// The asset first, because a test host or preview has no application icon
    /// of its own and would otherwise draw a blank tile.
    static var image: NSImage? {
        NSImage(named: "AppIcon") ?? NSApplication.shared.applicationIconImage
    }

    var body: some View {
        Group {
            if let image = Self.image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Palette.accent.color)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
