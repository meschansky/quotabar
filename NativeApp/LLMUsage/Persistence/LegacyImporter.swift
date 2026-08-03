import Foundation

/// Carries the SwiftBar widget's history into the native database.
///
/// The Python implementation stays installed as the rollback path, so its files
/// are read strictly read-only: nothing here writes, moves or deletes them.
struct LegacyImporter {

    /// Written only after the import transaction commits, so a crash mid-import
    /// retries rather than silently losing data.
    static let migrationKey = "legacy-import-v1"

    struct Result: Equatable {
        /// False when a previous run already completed the migration.
        var didImport = false
        var samplesImported = 0
        var linesSkipped = 0
        var periodsImported = 0
    }

    let store: HistoryStore
    let settings: SettingsStore?

    init(store: HistoryStore, settings: SettingsStore? = nil) {
        self.store = store
        self.settings = settings
    }

    static var defaultHistoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/llm-usage/history.jsonl")
    }

    static var defaultStateURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/llm-usage/state.json")
    }

    static var defaultPlansURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/llm-usage/plans.json")
    }

    /// Reads the plan prices the user wrote for the SwiftBar widget.
    ///
    /// Read-only and best-effort: a missing or malformed file simply means no
    /// prices, never an error. Nothing is ever written back to it.
    static func readPlans(at url: URL = defaultPlansURL) -> [ProviderID: SubscriptionPlan] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder.llmUsage
                .decode([String: SubscriptionPlan].self, from: data)
        else { return [:] }
        return decoded.reduce(into: [:]) { result, entry in
            if let provider = ProviderID(caseInsensitive: entry.key) {
                result[provider] = entry.value
            }
        }
    }

    @discardableResult
    func importIfNeeded(historyURL: URL? = defaultHistoryURL,
                        stateURL: URL? = defaultStateURL) async throws -> Result {
        guard try await store.metadata(Self.migrationKey) == nil else { return Result() }

        var result = Result(didImport: true)
        let imported = readSamples(at: historyURL)
        result.samplesImported = imported.samples.count
        result.linesSkipped = imported.skipped
        try await store.append(samples: imported.samples)

        if let periods = readPeriods(at: stateURL) {
            for (key, tracker) in periods {
                guard let (provider, label) = Self.split(key) else { continue }
                for period in tracker.done {
                    try await store.upsertCompletedPeriod(provider: provider,
                                                          label: label, period: period)
                    result.periodsImported += 1
                }
            }
            // The in-flight period is not in `done` yet, so it would be lost
            // unless it is carried across separately.
            if let settings, !periods.isEmpty {
                var trackers = settings.periodTrackers
                for (key, tracker) in periods where Self.split(key) != nil {
                    trackers[key] = PeriodTracker(currentEnd: tracker.currentEnd,
                                                  currentPeak: tracker.currentPeak,
                                                  done: [])
                }
                settings.periodTrackers = trackers
            }
        }

        try await store.setMetadata(Self.migrationKey, value: "1")
        return result
    }

    // MARK: - Reading

    private func readSamples(at url: URL?) -> (samples: [ActivitySample], skipped: Int) {
        guard let url, let contents = try? String(contentsOf: url, encoding: .utf8) else {
            return ([], 0)
        }
        var samples: [ActivitySample] = []
        var skipped = 0
        let decoder = JSONDecoder.llmUsage
        for line in contents.split(separator: "\n", omittingEmptySubsequences: true) {
            autoreleasepool {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { return }
                // A truncated final line, or a provider this build does not know,
                // must not cost the user the rest of their history.
                if let sample = try? decoder.decode(ActivitySample.self,
                                                    from: Data(trimmed.utf8)) {
                    samples.append(sample)
                } else {
                    skipped += 1
                }
            }
        }
        return (samples, skipped)
    }

    /// Just the `periods` map; every other key in `state.json` is transient.
    private func readPeriods(at url: URL?) -> [String: PeriodTracker]? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        struct LegacyState: Decodable { let periods: [String: PeriodTracker]? }
        return (try? JSONDecoder.llmUsage.decode(LegacyState.self, from: data))?.periods
    }

    /// "Claude:week" -> (.claude, "week")
    private static func split(_ key: String) -> (ProviderID, String)? {
        let parts = key.split(separator: ":", maxSplits: 1)
        guard parts.count == 2,
              let provider = ProviderID(caseInsensitive: String(parts[0]))
        else { return nil }
        return (provider, String(parts[1]))
    }
}
