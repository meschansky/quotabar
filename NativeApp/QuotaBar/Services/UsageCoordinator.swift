import Foundation

/// Owns one refresh cycle: fetch every provider, keep the failures contained,
/// record history, and publish what the UI shows.
@MainActor
final class UsageCoordinator: ObservableObject {

    /// Long enough for a slow network, short enough that one stuck provider
    /// never holds up the others.
    nonisolated static let defaultProviderTimeout: TimeInterval = 8

    @Published private(set) var snapshots: [UsageSnapshot] = []
    @Published private(set) var forecasts: [ProviderID: [UsageForecast]] = [:]
    @Published private(set) var advisor = AdvisorSummary()
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefresh: Date?

    private let providers: [any UsageProvider]
    private let history: HistoryStore
    private let settings: SettingsStore
    private let providerTimeout: TimeInterval
    private let now: @Sendable () -> Date

    private let notifications: NotificationService?
    private let planner = NotificationPlanning()
    private let forecastEngine = ForecastEngine()
    private let advisorEngine = AdvisorEngine()
    private let subscriptionEngine = SubscriptionEngine()

    /// Last successful fetch per provider — the source of stale fallback.
    private var lastGood: [ProviderID: UsageSnapshot] = [:]
    private var refreshTask: Task<Void, Never>?
    private var lastPrune: Date?
    private var scheduledTask: Task<Void, Never>?
    private var refreshObserver: (
        @MainActor @Sendable ([ProviderID: ConnectionState]) async -> Void
    )?

    init(providers: [any UsageProvider],
         history: HistoryStore,
         settings: SettingsStore,
         notifications: NotificationService? = nil,
         providerTimeout: TimeInterval = UsageCoordinator.defaultProviderTimeout,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.providers = providers
        self.history = history
        self.settings = settings
        self.notifications = notifications
        self.providerTimeout = providerTimeout
        self.now = now
    }

    func snapshot(for provider: ProviderID) -> UsageSnapshot? {
        snapshots.first { $0.provider == provider }
    }

    func observeRefreshes(
        _ observer: @escaping @MainActor @Sendable (
            [ProviderID: ConnectionState]
        ) async -> Void
    ) {
        refreshObserver = observer
    }

    // MARK: - Refresh

    /// Concurrent refreshes join the one already running rather than stacking up.
    func refresh() async {
        if let refreshTask {
            return await refreshTask.value
        }
        let task = Task { await performRefresh() }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    private func performRefresh() async {
        isRefreshing = true
        defer { isRefreshing = false }

        let timestamp = now()
        let enabledProviders = settings.enabledProviderIDs
        let results = await fetchAll(at: timestamp,
                                     enabledProviders: enabledProviders)

        var fresh: [UsageSnapshot] = []
        var connectionStates: [ProviderID: ConnectionState] = [:]
        for provider in ProviderCatalog.ordered(enabledProviders) {
            guard let result = results[provider] else { continue }
            switch result {
            case .success(let snapshot):
                connectionStates[provider] = .connected
                lastGood[provider] = snapshot
                fresh.append(snapshot)
            case .failure(let error):
                connectionStates[provider] = Self.connectionState(for: error)
                fresh.append(fallback(for: provider, error: error, at: timestamp))
            }
        }
        snapshots = fresh
        lastRefresh = timestamp

        await record(fresh, at: timestamp)
        await recomputeDerivedState(at: timestamp)
        raiseAlerts(at: timestamp)
        await refreshObserver?(connectionStates)
    }

    /// Says only what the policy allows, and only if the user asked to be told.
    private func raiseAlerts(at timestamp: Date) {
        guard settings.alertsEnabled, let notifications else { return }
        var memory = settings.alertMemory
        let enabledProviders = settings.enabledProviderIDs.filter {
            settings.alertsEnabled(for: $0)
        }
        let alerts = planner.plan(snapshots: snapshots, forecasts: forecasts,
                                  advisor: advisor, memory: &memory, now: timestamp,
                                  threshold: settings.alertThreshold,
                                  forecastAlertsEnabled: settings.forecastAlertsEnabled,
                                  enabledProviders: enabledProviders,
                                  // Continuity users get the richer handoff alert
                                  // instead of the older switch-provider duplicate.
                                  switchSuggestionsEnabled: !settings.continuityEnabled)
        settings.alertMemory = memory
        notifications.deliver(alerts)
    }

    // MARK: - Scheduling

    /// One owned task, so changing the interval never leaves two refresh loops
    /// running against each other.
    func startScheduling() {
        stopScheduling()
        let interval = settings.refreshInterval
        scheduledTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                await self?.refresh()
            }
        }
    }

    func stopScheduling() {
        scheduledTask?.cancel()
        scheduledTask = nil
    }

    private func fetchAll(
        at timestamp: Date,
        enabledProviders: Set<ProviderID>
    ) async -> [ProviderID: Result<UsageSnapshot, any Error>] {
        let timeout = providerTimeout
        return await withTaskGroup(
            of: (ProviderID, Result<UsageSnapshot, any Error>).self
        ) { group in
            for provider in providers where enabledProviders.contains(provider.id) {
                group.addTask {
                    do {
                        let snapshot = try await Self.withTimeout(timeout) {
                            try await provider.fetchUsage(now: timestamp)
                        }
                        return (provider.id, .success(snapshot))
                    } catch {
                        return (provider.id, .failure(error))
                    }
                }
            }
            var results: [ProviderID: Result<UsageSnapshot, any Error>] = [:]
            for await (id, result) in group { results[id] = result }
            return results
        }
    }

    /// Races the work against a sleep so a provider that never returns — a
    /// hung socket, an unanswered Keychain prompt — cannot stall the refresh.
    private static func withTimeout<T: Sendable>(
        _ seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw ProviderError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw ProviderError.timedOut }
            return first
        }
    }

    /// Last-known-good data, relabelled with its age; otherwise an error row.
    private func fallback(for provider: ProviderID, error: any Error,
                          at timestamp: Date) -> UsageSnapshot {
        if let cached = lastGood[provider] {
            let age = timestamp.timeIntervalSince(cached.fetchedAt)
            return UsageSnapshot(provider: provider, windows: cached.windows,
                                 status: .stale,
                                 detail: "stale \(Self.shortDuration(age))",
                                 fetchedAt: cached.fetchedAt)
        }
        return UsageSnapshot(provider: provider, windows: [],
                             status: Self.status(for: error),
                             detail: Self.safeMessage(for: error),
                             fetchedAt: timestamp)
    }

    private static func status(for error: any Error) -> ProviderStatus {
        if case .notInstalled = error as? ProviderError { return .notConnected }
        return .error
    }

    /// Derives connection health from the fetch already performed, avoiding a
    /// second provider probe (and, for Claude, a second credential read).
    nonisolated private static func connectionState(
        for error: any Error
    ) -> ConnectionState {
        guard let providerError = error as? ProviderError else {
            return .unavailable(safeMessage(for: error))
        }
        switch providerError {
        case .notInstalled:
            return .notInstalled
        case .needsLogin(let detail):
            return .needsLogin(detail)
        case .invalidPayload(let detail), .unavailable(let detail):
            return .unavailable(detail)
        case .timedOut:
            return .unavailable(providerError.displayMessage)
        }
    }

    /// Never let an error's text reach the UI unless we wrote it ourselves.
    ///
    /// A URL or underlying-library error can quote the request that failed —
    /// headers included — so anything we did not author is reduced to its
    /// domain and code.
    nonisolated static func safeMessage(for error: any Error) -> String {
        if let providerError = error as? ProviderError {
            return providerError.displayMessage
        }
        if let urlError = error as? URLError {
            return "network error \(urlError.errorCode)"
        }
        return "unavailable (error \((error as NSError).code))"
    }

    nonisolated static func shortDuration(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        if total >= 86_400 { return "\(total / 86_400)d" }
        if total >= 3_600 {
            let hours = total / 3_600, minutes = (total % 3_600) / 60
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        if total >= 60 { return "\(total / 60)m" }
        return "\(total)s"
    }

    /// "42 minutes", "1 hour 5 minutes", "3 hours" — spelled out for prose.
    ///
    /// `shortDuration` is for chips and countdowns where space is tight; this
    /// is for sentences, where "39m" reads as a typo. Shared so a notification
    /// body and a planner explanation phrase the same span identically.
    nonisolated static func proseDuration(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(1, Int(max(0, seconds) / 60))
        guard totalMinutes >= 60 else {
            return "\(totalMinutes) minute\(totalMinutes == 1 ? "" : "s")"
        }
        let (hours, minutes) = totalMinutes.quotientAndRemainder(dividingBy: 60)
        let hourText = "\(hours) hour\(hours == 1 ? "" : "s")"
        guard minutes > 0 else { return hourText }
        return hourText + " \(minutes) minute\(minutes == 1 ? "" : "s")"
    }

    /// "Updated 1m ago", "Refreshing…", or "Not checked yet".
    ///
    /// Shared by the popover footer and the dashboard rail so the two can never
    /// disagree about how long ago a refresh was — and so neither can imply a
    /// refresh that has not happened.
    nonisolated static func refreshStatus(prefix: String,
                                          isRefreshing: Bool,
                                          lastRefresh: Date?,
                                          now: Date) -> String {
        if isRefreshing { return "Refreshing…" }
        guard let lastRefresh else { return "Not checked yet" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return prefix + " "
            + formatter.localizedString(for: lastRefresh, relativeTo: now)
    }

    // MARK: - Recording

    private func record(_ snapshots: [UsageSnapshot], at timestamp: Date) async {
        // Stale rows keep their original fetch time, so re-recording them is a
        // no-op rather than a fabricated flat reading at the current instant.
        let samples = snapshots.flatMap { $0.samples() }
        try? await history.append(samples: samples)

        var trackers = settings.periodTrackers
        for snapshot in snapshots where snapshot.hasUsableUsage {
            subscriptionEngine.updatePeriods(&trackers, snapshot: snapshot)
        }
        // A finished period moves out of settings and into the database, where
        // it outlives both the raw samples and any preference reset.
        for (key, tracker) in trackers where !tracker.done.isEmpty {
            guard let (provider, label) = Self.split(key) else { continue }
            for period in tracker.done {
                try? await history.upsertCompletedPeriod(provider: provider,
                                                         label: label, period: period)
            }
            trackers[key]?.done = []
        }
        settings.periodTrackers = trackers

        if lastPrune == nil || timestamp.timeIntervalSince(lastPrune!) >= 86_400 {
            lastPrune = timestamp
            let cutoff = timestamp.addingTimeInterval(-HistoryStore.retention)
            try? await history.pruneSamples(olderThan: cutoff)
            // Aggregate activity attribution expires on the same 14-day clock
            // as the raw samples it was derived from. Its failure is isolated:
            // usage recording has already succeeded by this point.
            try? await history.pruneActivityAttribution(olderThan: cutoff)
            // Spike events expire on the same 14-day clock, and for the same
            // reason: they are derived from samples that no longer exist.
            try? await history.pruneSpikeEvents(olderThan: cutoff)
        }
    }

    private func recomputeDerivedState(at timestamp: Date) async {
        let samples = (try? await history.samples()) ?? []

        var computed: [ProviderID: [UsageForecast]] = [:]
        for snapshot in snapshots where snapshot.hasUsableUsage {
            computed[snapshot.provider] = snapshot.windows.map { window in
                let windowSamples = samples.filter {
                    $0.provider == snapshot.provider && $0.label == window.label
                }
                let key = Self.alertKey(provider: snapshot.provider, window: window)
                return forecastEngine.forecast(
                    window: window, samples: windowSamples, now: timestamp,
                    previousState: settings.alertMemory.alerts[key]?.state)
            }
        }
        forecasts = computed
        let enabled = settings.enabledProviderIDs
        let enabledPlans = settings.plans.filter { enabled.contains($0.key) }
        let enabledPeriods = await reportPeriods().filter { key, _ in
            Self.split(key).map { enabled.contains($0.0) } ?? false
        }
        advisor = advisorEngine.summarize(snapshots: snapshots, forecasts: computed,
                                          history: samples,
                                          periods: enabledPeriods,
                                          plans: enabledPlans, now: timestamp)
    }

    /// Completed periods live in the database; the in-flight one lives in
    /// settings. The report needs both.
    private func reportPeriods() async -> [String: PeriodTracker] {
        var combined = settings.periodTrackers
        for (key, tracker) in combined {
            guard let (provider, label) = Self.split(key) else { continue }
            let done = (try? await history.completedPeriods(provider: provider,
                                                            label: label)) ?? []
            combined[key] = PeriodTracker(currentEnd: tracker.currentEnd,
                                          currentPeak: tracker.currentPeak,
                                          done: done)
        }
        return combined
    }

    /// Identifies one provider/window/billing-period for alert debouncing.
    nonisolated static func alertKey(provider: ProviderID, window: UsageWindow) -> String {
        let reset = window.resetsAt.map { Int($0.timeIntervalSince1970) } ?? 0
        return "\(provider.rawValue):\(window.label):\(reset)"
    }

    private static func split(_ key: String) -> (ProviderID, String)? {
        let parts = key.split(separator: ":", maxSplits: 1)
        guard parts.count == 2,
              let provider = ProviderID(caseInsensitive: String(parts[0]))
        else { return nil }
        return (provider, String(parts[1]))
    }
}
