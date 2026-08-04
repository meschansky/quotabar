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

    /// Set when the database could not be opened at all, so the UI can say so
    /// instead of showing an empty dashboard that never fills.
    @Published private(set) var startupError: String?
    @Published private(set) var didImportLegacyData = false
    @Published private(set) var connectionStates: [ProviderID: ConnectionState] = [:]

    /// Everything the context pages show. Empty until the first
    /// `refreshContext()` completes.
    @Published private(set) var context = ContextPresentation(
        ledger: ContextLedger(items: [], scope: .global, measured: nil),
        evidence: nil, now: Date())

    /// Overridable only so tests can point scanning at a fixture instead of
    /// the real home directory; production always uses the real one.
    private let homeDirectory: URL
    private let providers: [any UsageProvider]

    init(settings: SettingsStore = SettingsStore(),
         history: HistoryStore? = nil,
         providers: [any UsageProvider]? = nil,
         homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory())) {
        self.settings = settings
        self.homeDirectory = homeDirectory
        let configuredProviders = providers ?? Self.liveProviders(settings: settings)
        self.providers = configuredProviders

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
        self.coordinator.observeRefreshes { [weak self] states in
            self?.connectionStates = states
        }
    }

    static func liveProviders(settings: SettingsStore) -> [any UsageProvider] {
        var gemini = GeminiProvider()
        gemini.dailyCap = settings.geminiDailyCap
        // Declaration order is display order.
        return [ClaudeProvider(), CodexProvider(), GrokProvider(), gemini]
    }

    /// First-launch work, then the first refresh.
    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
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

    /// Asks each provider whether it could report at all. This is an explicit
    /// probe; normal refreshes reuse their fetch results instead.
    func detectProviders() async -> [ProviderID: ConnectionState] {
        var states: [ProviderID: ConnectionState] = [:]
        for provider in providers {
            states[provider.id] = await provider.detect()
        }
        connectionStates = states
        return states
    }

    var needsOnboarding: Bool {
        CommandLine.arguments.contains("-showOnboarding")
            || !settings.hasCompletedOnboarding
    }

    func completeOnboarding() {
        settings.hasCompletedOnboarding = true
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

    /// Brings the SwiftBar widget's history across on first launch. The source
    /// files are only read; the widget keeps working either way.
    func importLegacyDataIfNeeded() async {
        let importer = LegacyImporter(store: history, settings: settings)
        if let result = try? await importer.importIfNeeded() {
            didImportLegacyData = result.didImport && result.samplesImported > 0
        }
    }
}
