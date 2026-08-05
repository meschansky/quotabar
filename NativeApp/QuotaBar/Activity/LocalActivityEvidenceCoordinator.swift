import Foundation

/// The one owner of the local evidence sources.
///
/// The sources are incremental readers: a scan consumes the records it reads
/// and advances the cursor past them. If two features each scanned for
/// themselves, whichever ran second would silently see nothing. So this hub
/// scans once per refresh and hands the same batches to every consumer.
///
/// It decides nothing about what the evidence means — allocation, spike
/// detection and presentation all belong to the consumers. It owns only the
/// scan and the scanner lifecycle: while `enabled` is false nothing is read at
/// all, and the transition to false clears scanner state exactly once.
///
/// Batches pass through untouched, including the transient session evidence
/// they carry, which is never persisted, logged, or copied anywhere here.
actor LocalActivityEvidenceCoordinator {
    private let sources: [any ActivityEvidenceSource]
    private let home: URL
    /// Latches the enabled→disabled edge so opting out resets the scanners
    /// once, rather than on every refresh for as long as the feature is off.
    private var wasEnabled = false

    init(sources: [any ActivityEvidenceSource] = [ClaudeActivityEvidenceSource(),
                                                  CodexActivityEvidenceSource()],
         home: URL) {
        self.sources = sources
        self.home = home
    }

    /// Scans every source once over the retention window and returns one batch
    /// per source. Sources are visited in configured order, so the result never
    /// depends on dictionary ordering, and one source failing only marks its
    /// own batch — it cannot suppress another's.
    func refresh(enabled: Bool, now: Date) async -> [ProviderID: ActivityEvidenceBatch] {
        guard enabled else {
            if wasEnabled { for source in sources { await source.reset() } }
            wasEnabled = false
            return [:]
        }
        wasEnabled = true
        let since = now.addingTimeInterval(-HistoryStore.retention)
        var result: [ProviderID: ActivityEvidenceBatch] = [:]
        for source in sources {
            result[source.provider] = await source.scan(home: home, since: since)
        }
        return result
    }

    /// Clears scanner state without changing consent, for the delete action.
    func reset() async {
        for source in sources { await source.reset() }
        wasEnabled = false
    }
}
