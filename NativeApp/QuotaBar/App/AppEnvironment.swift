import Foundation

/// Builds the object graph once and hands it to the UI.
///
/// Nothing here reaches the network or the Keychain on its own — that only
/// happens when a refresh runs.
@MainActor
final class AppEnvironment: ObservableObject {

    let settings: SettingsStore
    let history: HistoryStore
    let coordinator: UsageCoordinator
    let notifications: NotificationService
    let loginItem: LoginItemService
    let updates: UpdateController
    let contextEngine = ContextEngine()
    let evidence = SessionEvidence()
    let continuity: ContinuityCoordinator
    let handoffActions: HandoffActionService
    let activity: ActivityAttributionCoordinator
    let spikeGuard: SpikeGuardCoordinator
    let spikeGuardActions = SpikeGuardActionService()
    /// The single owner of the local evidence sources. One scan per refresh
    /// feeds every consumer, because the sources are incremental readers and
    /// the second scanner of a refresh would find nothing left to read.
    let activityEvidence: LocalActivityEvidenceCoordinator

    /// Set when the database could not be opened at all, so the UI can say so
    /// instead of showing an empty dashboard that never fills.
    @Published private(set) var startupError: String?
    @Published private(set) var didImportLegacyData = false
    @Published private(set) var connectionStates: [ProviderID: ConnectionState] = [:]
    @Published private(set) var discoveryStates: [ProviderID: ProviderDiscoveryState] = [:]
    /// Owned here so menu-bar Continuity actions can open the Continuity page.
    @Published var dashboardSelection: DashboardSelection = .default

    /// Everything the context pages show. Marked as still scanning until the
    /// first `refreshContext()` completes, so opening the page before then
    /// says so rather than showing an empty ledger as though it were the
    /// answer.
    @Published private(set) var context = ContextPresentation(
        ledger: ContextLedger(items: [], scope: .global, measured: nil),
        evidence: nil, now: Date(), isScanning: true)

    /// Overridable only so tests can point scanning at a fixture instead of
    /// the real home directory; production always uses the real one.
    private let homeDirectory: URL
    private let providers: [any UsageProvider]
    private let discoveryService: ProviderDiscoveryService
    /// Fixture-only: seeds canned history before the first refresh so a UI
    /// fixture can show a full breakdown without reading anything real.
    private let launchSeed: (@Sendable (HistoryStore) async -> Void)?

    init(settings: SettingsStore = SettingsStore(),
         history: HistoryStore? = nil,
         providers: [any UsageProvider]? = nil,
         discoveryService: ProviderDiscoveryService? = nil,
         homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory()),
         activitySources: [any ActivityEvidenceSource]? = nil,
         launchSeed: (@Sendable (HistoryStore) async -> Void)? = nil) {
        self.launchSeed = launchSeed
        self.settings = settings
        self.homeDirectory = homeDirectory
        let configuredProviders = providers ?? Self.liveProviders(settings: settings)
        self.providers = configuredProviders
        self.discoveryService = discoveryService
            ?? ProviderDiscoveryService.live(homeDirectory: homeDirectory)

        let store: HistoryStore
        var failure: String?
        if let history {
            store = history
        } else {
            do {
                store = try HistoryStore(path: try HistoryStore.defaultDatabaseURL().path)
            } catch {
                // An in-memory database keeps the app usable for this launch;
                // history simply will not persist.
                failure = "usage history is unavailable this session"
                store = (try? HistoryStore(path: ":memory:"))!
            }
        }
        self.history = store
        self.startupError = failure

        let notifications = NotificationService()
        self.notifications = notifications
        self.loginItem = LoginItemService(settings: settings)
        self.updates = UpdateController(checker: SparkleUpdateChecker(),
                                        settings: settings)
        self.coordinator = UsageCoordinator(
            providers: configuredProviders,
            history: store,
            settings: settings,
            notifications: notifications)
        self.continuity = ContinuityCoordinator(relayStore: settings)
        self.handoffActions = HandoffActionService()
        self.activity = ActivityAttributionCoordinator(history: store,
                                                       settings: settings)
        self.spikeGuard = SpikeGuardCoordinator(history: store, settings: settings)
        self.activityEvidence = activitySources.map {
            LocalActivityEvidenceCoordinator(sources: $0, home: homeDirectory)
        } ?? LocalActivityEvidenceCoordinator(home: homeDirectory)
        self.coordinator.observeRefreshes { [weak self] states in
            guard let self else { return }
            self.connectionStates = states
            await self.refreshContinuity()
            await self.refreshLocalInsights()
        }
    }

    static func liveProviders(settings: SettingsStore) -> [any UsageProvider] {
        ProviderAdapterRegistry.makeProviders(settings: settings)
    }

    /// First-launch work, then the first refresh.
    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        await launchSeed?(history)
        await prepareProviderSelectionIfNeeded()
        importPlansIfNeeded()
        await importLegacyDataIfNeeded()
        // Asked for only because the user turned alerts on, never at first launch.
        if settings.alertsEnabled {
            await notifications.requestAuthorizationIfNeeded()
        }
        await coordinator.refresh()
        coordinator.startScheduling()
        await refreshContext()
    }

    /// Rebuilds the context ledger. Scanning is filesystem work, so it
    /// happens off the main actor and only the finished presentation comes
    /// back.
    ///
    /// The evidence scan opens Claude Code transcripts — everything the user
    /// has ever typed to it — so it is opt-in: `evidence.scan(...)` is only
    /// ever reached when `settings.sessionEvidenceEnabled` is true. With the
    /// flag off, this function does not construct the scan call at all, not
    /// merely discard its result.
    func refreshContext() async {
        let home = homeDirectory
        let wantsEvidence = settings.sessionEvidenceEnabled

        let summary: SessionEvidence.Summary? = wantsEvidence
            ? await evidence.scan(
                projectsRoot: home.appendingPathComponent(".claude/projects"),
                since: Date().addingTimeInterval(-SessionEvidence.lookback))
            : nil

        let engine = contextEngine
        let ledger = await Task.detached(priority: .utility) {
            engine.ledger(home: home, project: nil, measured: summary?.measured)
        }.value

        context = ContextPresentation(ledger: ledger, evidence: summary, now: Date())
    }

    /// The one place the evidence toggle takes effect: persists the choice
    /// and immediately reflects it, so turning it on populates the
    /// evidence-derived fields and turning it off clears them right away —
    /// rather than leaving stale data on screen until the app is relaunched.
    func setSessionEvidenceEnabled(_ enabled: Bool) async {
        settings.sessionEvidenceEnabled = enabled
        await refreshContext()
    }

    /// Whether anything still needs the local evidence sources. Read *after*
    /// a consent has been written, never before: a stale read here would scan
    /// for a feature the user has just turned off.
    private var wantsLocalEvidence: Bool {
        settings.activityBreakdownEnabled || settings.spikeGuardEnabled
    }

    /// Scans local evidence once and feeds every consumer of it. The scan is
    /// gated on consent here, so with both features off nothing is read at all
    /// — not read and discarded.
    ///
    /// One scan, two consumers, in that order and never separately: the
    /// sources are incremental readers, so a batch that reaches only one
    /// consumer is a batch the other has permanently lost.
    ///
    /// Isolated on purpose: this runs after usage, discovery and Continuity
    /// work have already completed, and it cannot fail them.
    func refreshLocalInsights(now: Date = Date()) async {
        let batches = await activityEvidence.refresh(enabled: wantsLocalEvidence, now: now)
        await activity.refresh(snapshots: coordinator.snapshots, now: now,
                               batches: batches)
        await spikeGuard.refresh(snapshots: coordinator.snapshots,
                                 advisor: coordinator.advisor,
                                 batches: batches, now: now)
        notifications.deliver(plannedSpikeAlerts())
    }

    /// The wording for whatever Spike Guard is asking to say right now.
    ///
    /// Separate from delivery so the whole chain — which window asked, which
    /// event it belongs to, which settings gate it, and what the body ends up
    /// saying — is observable without scheduling a notification.
    ///
    /// The coordinator rebuilds `pendingNotifications` on every refresh, so an
    /// ask that is not spoken here is not spoken later. Contributors are never
    /// consulted: the planner is handed aggregates and nothing else.
    func plannedSpikeAlerts() -> [NotificationPlanning.Alert] {
        guard settings.alertsEnabled, settings.spikeGuardEnabled else { return [] }
        // Sorted so two providers spiking at once always alert in the same
        // order rather than in dictionary order.
        return spikeGuard.pendingNotifications
            .sorted { ($0.key.provider.rawValue, $0.key.label)
                        < ($1.key.provider.rawValue, $1.key.label) }
            .compactMap { key, request in
                SpikeGuardNotificationPlanning.plan(
                    assessment: spikeGuard.assessments[key], request: request,
                    globalAlertsEnabled: settings.alertsEnabled,
                    providerAlertsEnabled: settings.alertsEnabled(for: key.provider),
                    spikeGuardEnabled: settings.spikeGuardEnabled)
            }
    }

    /// The Spike Guard card's inputs for one provider, or `nil` when there is
    /// nothing to draw. Every string and number belongs to the presentation;
    /// this only chooses which window the card is about.
    func spikeGuardPresentation(for provider: ProviderID, now: Date = Date())
        -> SpikeGuardPresentation? {
        guard settings.spikeGuardEnabled,
              let focus = spikeGuard.focus(provider: provider) else { return nil }
        let value = SpikeGuardPresentation.make(
            assessment: focus.assessment,
            contributors: spikeGuard.contributors[focus.key] ?? [],
            globalAlertsEnabled: settings.alertsEnabled
                && settings.alertsEnabled(for: provider),
            now: now)
        return value.state == .hidden ? nil : value
    }

    /// Records the user's answer to the window the card is showing. The key is
    /// resolved here, from the same `focus` the card was built from, so the
    /// answer can never land on a different window than the one they read.
    func performSpikeGuardAction(_ action: SpikeGuardUserAction,
                                 provider: ProviderID, now: Date = Date()) async {
        guard let focus = spikeGuard.focus(provider: provider) else { return }
        await spikeGuard.perform(action, for: focus.key, now: now)
    }

    /// Copies the aggregate switch guidance for a provider's current spike.
    /// Nothing about a project or session is available to it.
    @discardableResult
    func copySpikeGuardGuidance(for provider: ProviderID) -> Bool {
        guard let alternative = spikeGuard.focus(provider: provider)?
                .assessment.recommendation?.alternative else { return false }
        return spikeGuardActions.copySwitchGuidance(from: provider,
                                                   to: alternative)
    }

    /// Deletes stored spike events without revoking consent, the way
    /// `deleteActivityHistory` does for attribution.
    func clearSpikeGuardHistory() async {
        await spikeGuard.clearHistory()
    }

    /// Activity Breakdown's own opt-in. Enabling scans immediately; disabling
    /// deletes the stored aggregates and, if nothing else wants them, resets
    /// every scanner.
    func setActivityBreakdownEnabled(_ enabled: Bool) async {
        settings.activityBreakdownEnabled = enabled
        let now = Date()
        let batches = await activityEvidence.refresh(enabled: wantsLocalEvidence, now: now)
        await activity.setEnabled(enabled, snapshots: coordinator.snapshots,
                                  now: now, batches: batches)
        // Whatever that scan read is Spike Guard's only copy of it.
        await spikeGuard.refresh(snapshots: coordinator.snapshots,
                                 advisor: coordinator.advisor,
                                 batches: batches, now: now)
    }

    /// Adaptive Spike Guard's own opt-in, independent of Activity Breakdown in
    /// both directions: opting out here deletes spike events and clears the
    /// guard's state, and leaves attribution rows and consent alone.
    func setSpikeGuardEnabled(_ enabled: Bool) async {
        settings.spikeGuardEnabled = enabled
        let now = Date()
        let batches = await activityEvidence.refresh(enabled: wantsLocalEvidence, now: now)
        await activity.refresh(snapshots: coordinator.snapshots, now: now,
                               batches: batches)
        if enabled {
            await spikeGuard.refresh(snapshots: coordinator.snapshots,
                                     advisor: coordinator.advisor,
                                     batches: batches, now: now)
        } else {
            await spikeGuard.disable()
        }
    }

    /// Deletes stored activity aggregates without changing the consent. The
    /// scanners are reset too, so nothing already read can be re-attributed.
    func deleteActivityHistory() async {
        await activityEvidence.reset()
        await activity.deleteStoredAttribution(snapshots: coordinator.snapshots)
    }

    /// Continuity Mode has its own explicit opt-in, independent of Context
    /// Ledger's tool-name evidence consent. Disabled refreshes never scan.
    func setContinuityEnabled(_ enabled: Bool) async {
        settings.continuityEnabled = enabled
        if enabled {
            await refreshContinuity()
        } else {
            continuity.clearSensitiveState()
        }
    }

    /// Refresh Continuity from current advisor/forecast state. No-ops while
    /// Continuity is off so app launch never enumerates transcript roots.
    func refreshContinuity() async {
        guard settings.continuityEnabled else {
            if continuity.state != .disabled {
                continuity.clearSensitiveState()
            }
            return
        }
        let enabled = Set(settings.enabledProviderIDs)
        let now = Date()
        await continuity.refresh(
            enabled: true,
            home: homeDirectory,
            snapshots: coordinator.snapshots,
            forecasts: coordinator.forecasts,
            advisor: coordinator.advisor,
            enabledProviders: enabled,
            connectionStates: connectionStates,
            now: now)
        deliverContinuityAlertIfNeeded(now: now)
    }

    /// Delivers at most one Continuity alert per distinct suggestion fingerprint.
    private func deliverContinuityAlertIfNeeded(now: Date) {
        guard settings.alertsEnabled else { return }
        let suggestion: ContinuitySuggestion?
        if case .ready(_, let value) = continuity.state {
            suggestion = value
        } else {
            suggestion = nil
        }
        let result = ContinuityNotificationPlanning.plan(
            suggestion: suggestion,
            continuityEnabled: settings.continuityEnabled,
            continuityAlertsEnabled: settings.continuityAlertsEnabled,
            globalAlertsEnabled: settings.alertsEnabled,
            memory: settings.continuityAlertMemory,
            now: now)
        settings.continuityAlertMemory = result.memory
        if let alert = result.alert {
            notifications.deliver([alert])
        }

        let relayResult = ContinuityNotificationPlanning.planRelay(
            relays: continuity.relays,
            continuityEnabled: settings.continuityEnabled,
            continuityAlertsEnabled: settings.continuityAlertsEnabled,
            globalAlertsEnabled: settings.alertsEnabled,
            memory: settings.continuityAlertMemory,
            now: now)
        settings.continuityAlertMemory = relayResult.memory
        if let alert = relayResult.alert {
            notifications.deliver([alert])
        }
    }

    /// Performs only cached, local installation discovery. Provider adapters
    /// are deliberately not consulted because some of them read credentials.
    @discardableResult
    func discoverProviders(force: Bool = false) async
        -> [ProviderID: ProviderDiscoveryState] {
        discoveryStates = Dictionary(uniqueKeysWithValues:
            ProviderCatalog.entries.map { ($0.id, .detecting) })
        let states = await discoveryService.discover(force: force)
        discoveryStates = states
        return states
    }

    var needsOnboarding: Bool {
        CommandLine.arguments.contains("-showOnboarding")
            || !settings.hasCompletedOnboarding
    }

    func completeOnboarding() {
        settings.hasCompletedOnboarding = true
    }

    func setProviderEnabled(_ provider: ProviderID, enabled: Bool) async {
        settings.setProviderEnabled(provider, enabled: enabled)
        await coordinator.refresh()
    }

    func setPrimaryProvider(_ provider: ProviderID) {
        settings.setPrimaryProvider(provider)
    }

    /// Applies a changed refresh interval without leaving the old loop running.
    func rescheduleRefresh() {
        coordinator.startScheduling()
    }

    func enableAlerts(_ enabled: Bool) async {
        settings.alertsEnabled = enabled
        if enabled { await notifications.requestAuthorizationIfNeeded() }
    }

    /// Carries the widget's `plans.json` prices across, once. The file is read
    /// and left exactly as it was.
    private func importPlansIfNeeded() {
        guard !settings.hasImportedPlans else { return }
        settings.hasImportedPlans = true
        let plans = LegacyImporter.readPlans()
        guard !plans.isEmpty else { return }
        settings.plans = settings.plans.merging(plans) { existing, _ in existing }
    }

    private var hasStarted = false

    private func prepareProviderSelectionIfNeeded() async {
        settings.migrateProviderSelectionIfNeeded(
            isExistingUser: settings.hasCompletedOnboarding,
            retainedProviders: Set(settings.plans.keys))
        guard !settings.hasInitializedProviderSelection else { return }
        let states = await discoverProviders()
        settings.initializeProviderSelection(
            readyProviders: ProviderDiscoveryService.readyProviders(in: states))
    }

    /// Brings the SwiftBar widget's history across on first launch. The source
    /// files are only read; the widget keeps working either way.
    func importLegacyDataIfNeeded() async {
        let importer = LegacyImporter(store: history, settings: settings)
        if let result = try? await importer.importIfNeeded() {
            didImportLegacyData = result.didImport && result.samplesImported > 0
        }
    }
}
