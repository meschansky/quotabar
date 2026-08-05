import Foundation

/// Orchestrates opt-in activity attribution: allocate the evidence batches the
/// shared scan produced against recorded usage history, and publish per-window
/// breakdowns.
///
/// It does not scan. `LocalActivityEvidenceCoordinator` owns the sources and
/// scans once per refresh, because the sources are incremental readers and a
/// second scan would find the records already consumed. A provider with no
/// batch had no source, and is reported as unsupported.
///
/// Every path here is failure-isolated. A batch that could not be read, a store
/// that cannot answer, or a provider with no adapter marks only that provider
/// and never propagates to usage refresh, forecasting, notifications, Context,
/// Planner, or Continuity.
@MainActor
final class ActivityAttributionCoordinator: ObservableObject {
    enum ProviderState: Equatable, Sendable {
        case disabled, scanning, ready, unsupported, failed
    }

    @Published private(set) var providerStates: [ProviderID: ProviderState] = [:]
    @Published private(set) var breakdowns: [ProviderID: [String: ActivityBreakdown]] = [:]

    private let history: HistoryStore
    private let settings: SettingsStore
    private let engine = ActivityAttributionEngine()

    init(history: HistoryStore, settings: SettingsStore) {
        self.history = history
        self.settings = settings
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

    /// Allocates `batches` — produced by one shared scan — against history. A
    /// provider missing from `batches` had no source and stays unsupported.
    func refresh(snapshots: [UsageSnapshot], now: Date,
                 batches: [ProviderID: ActivityEvidenceBatch]) async {
        guard settings.activityBreakdownEnabled else {
            providerStates = Dictionary(
                snapshots.map { ($0.provider, ProviderState.disabled) },
                uniquingKeysWith: { first, _ in first })
            breakdowns = [:]
            return
        }

        let cutoff = now.addingTimeInterval(-HistoryStore.retention)
        var next: [ProviderID: [String: ActivityBreakdown]] = [:]

        for snapshot in snapshots where snapshot.hasUsableUsage {
            let supported = batches[snapshot.provider] != nil
            providerStates[snapshot.provider] = supported ? .scanning : .unsupported
            let batch = batches[snapshot.provider] ?? ActivityEvidenceBatch()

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
                        liveSegmentCount: supported ? batch.segments.count : nil)
                    else { continue }
                    next[snapshot.provider, default: [:]][window.label] = value
                }

                providerStates[snapshot.provider] = !supported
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

    func setEnabled(_ enabled: Bool, snapshots: [UsageSnapshot], now: Date,
                    batches: [ProviderID: ActivityEvidenceBatch]) async {
        settings.activityBreakdownEnabled = enabled
        if enabled {
            await refresh(snapshots: snapshots, now: now, batches: batches)
        } else {
            await deleteEverything(snapshots: snapshots)
        }
    }

    /// The user-facing delete action. Usable while the feature is on, so
    /// someone can clear history without also opting out.
    func deleteStoredAttribution(snapshots: [UsageSnapshot]) async {
        await deleteEverything(snapshots: snapshots)
    }

    /// Clears the aggregates this coordinator owns. Resetting the scanners is
    /// the shared hub's lifecycle, not this one's, because the same scanners
    /// feed other consumers.
    private func deleteEverything(snapshots: [UsageSnapshot]) async {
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
