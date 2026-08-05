import Foundation

/// Orchestrates opt-in activity attribution: scan bounded local evidence,
/// allocate it against recorded usage history, and publish per-window
/// breakdowns.
///
/// Every path here is failure-isolated. A source that cannot read, a store that
/// cannot answer, or a provider with no adapter marks only that provider and
/// never propagates to usage refresh, forecasting, notifications, Context,
/// Planner, or Continuity.
@MainActor
final class ActivityAttributionCoordinator: ObservableObject {
    enum ProviderState: Equatable, Sendable {
        case disabled, scanning, ready, unsupported, failed
    }

    @Published private(set) var providerStates: [ProviderID: ProviderState] = [:]
    @Published private(set) var breakdowns: [ProviderID: [String: ActivityBreakdown]] = [:]

    private let sources: [any ActivityEvidenceSource]
    private let history: HistoryStore
    private let settings: SettingsStore
    private let engine = ActivityAttributionEngine()
    private let home: URL

    init(sources: [any ActivityEvidenceSource] = [ClaudeActivityEvidenceSource(),
                                                  CodexActivityEvidenceSource()],
         history: HistoryStore,
         settings: SettingsStore,
         home: URL) {
        self.sources = sources
        self.history = history
        self.settings = settings
        self.home = home
    }

    /// Aggregate-only diagnostics signal: nil while opted out, otherwise
    /// whether every scanned provider reported a successful batch. It carries
    /// no category, percentage, count, path, or error text.
    var lastScanSucceeded: Bool? {
        guard settings.activityBreakdownEnabled else { return nil }
        return !providerStates.values.contains(.failed)
    }

    func breakdown(provider: ProviderID, label: String) -> ActivityBreakdown? {
        breakdowns[provider]?[label]
    }

    func refresh(snapshots: [UsageSnapshot], now: Date) async {
        guard settings.activityBreakdownEnabled else {
            providerStates = Dictionary(
                snapshots.map { ($0.provider, ProviderState.disabled) },
                uniquingKeysWith: { first, _ in first })
            breakdowns = [:]
            return
        }

        let cutoff = now.addingTimeInterval(-HistoryStore.retention)
        let sourceByProvider = Dictionary(
            sources.map { ($0.provider, $0) }, uniquingKeysWith: { first, _ in first })
        var next: [ProviderID: [String: ActivityBreakdown]] = [:]

        for snapshot in snapshots where snapshot.hasUsableUsage {
            let source = sourceByProvider[snapshot.provider]
            providerStates[snapshot.provider] = source == nil ? .unsupported : .scanning

            let lastEnd = try? await history.latestActivityAttributionEnd(
                provider: snapshot.provider)
            let scanSince = max(cutoff, lastEnd ?? cutoff)
            let batch: ActivityEvidenceBatch
            if let source {
                batch = await source.scan(home: home, since: scanSince)
            } else {
                batch = ActivityEvidenceBatch()
            }

            do {
                let samples = try await history.samples(
                    provider: snapshot.provider, since: cutoff)
                let slices = engine.allocate(samples: samples, segments: batch.segments)
                try await history.replaceActivityAttribution(slices)

                for window in snapshot.windows {
                    let retained = try await history.activityAttribution(
                        provider: snapshot.provider, label: window.label,
                        resetsAt: window.resetsAt)
                    guard let value = engine.reconcile(
                        snapshot: snapshot, label: window.label, slices: retained,
                        liveSegmentCount: source == nil ? nil : batch.segments.count)
                    else { continue }
                    next[snapshot.provider, default: [:]][window.label] = value
                }

                providerStates[snapshot.provider] = source == nil
                    ? .unsupported
                    : (batch.succeeded ? .ready : .failed)
            } catch {
                // Content-free by construction: the store's errors never carry
                // transcript bytes, and nothing from `error` is published.
                providerStates[snapshot.provider] = .failed
            }
        }

        breakdowns = next
    }

    func setEnabled(_ enabled: Bool, snapshots: [UsageSnapshot], now: Date) async {
        settings.activityBreakdownEnabled = enabled
        if enabled {
            await refresh(snapshots: snapshots, now: now)
        } else {
            await deleteEverything(snapshots: snapshots)
        }
    }

    /// The user-facing delete action. Usable while the feature is on, so
    /// someone can clear history without also opting out.
    func deleteStoredAttribution(snapshots: [UsageSnapshot]) async {
        await deleteEverything(snapshots: snapshots)
    }

    private func deleteEverything(snapshots: [UsageSnapshot]) async {
        for source in sources { await source.reset() }
        try? await history.clearActivityAttribution()
        breakdowns = [:]
        let disabled = settings.activityBreakdownEnabled
            ? ProviderState.scanning : .disabled
        var states = providerStates.mapValues { _ in disabled }
        for snapshot in snapshots where states[snapshot.provider] == nil {
            states[snapshot.provider] = disabled
        }
        providerStates = states
    }
}
