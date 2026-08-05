import Foundation

/// The usage history: raw samples that expire, and period peaks that do not.
///
/// An actor because SQLite work must stay off the main thread and off each
/// other's toes; `SQLiteDatabase` itself is deliberately not `Sendable`.
actor HistoryStore {

    /// Raw samples older than this are pruned; period peaks outlive them.
    static let retention: TimeInterval = 14 * 86_400

    private let database: SQLiteDatabase

    private static let schema = """
        CREATE TABLE IF NOT EXISTS samples (
          ts REAL NOT NULL,
          provider TEXT NOT NULL,
          label TEXT NOT NULL,
          used_pct REAL NOT NULL,
          resets_at REAL NOT NULL DEFAULT 0,
          approximate INTEGER NOT NULL DEFAULT 0,
          PRIMARY KEY (ts, provider, label, resets_at)
        );

        CREATE TABLE IF NOT EXISTS completed_periods (
          provider TEXT NOT NULL,
          label TEXT NOT NULL,
          period_end REAL NOT NULL,
          peak REAL NOT NULL,
          PRIMARY KEY (provider, label, period_end)
        );

        CREATE TABLE IF NOT EXISTS metadata (
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL
        );

        CREATE INDEX IF NOT EXISTS samples_by_window
          ON samples (provider, label, ts);

        CREATE TABLE IF NOT EXISTS activity_attribution (
          interval_start REAL NOT NULL,
          interval_end REAL NOT NULL,
          provider TEXT NOT NULL,
          label TEXT NOT NULL,
          resets_at REAL NOT NULL DEFAULT 0,
          category TEXT NOT NULL,
          quota_delta REAL NOT NULL,
          confidence TEXT NOT NULL,
          PRIMARY KEY (
            interval_start, interval_end, provider, label, resets_at, category
          )
        );

        CREATE INDEX IF NOT EXISTS activity_by_window
          ON activity_attribution (provider, label, resets_at, interval_start);
        """

    init(database: SQLiteDatabase) throws {
        self.database = database
        try database.execute(Self.schema)
    }

    init(path: String) throws {
        try self.init(database: SQLiteDatabase(path: path))
    }

    /// `~/Library/Application Support/app.quotabar.QuotaBar/history.sqlite3`
    static func defaultDatabaseURL() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory,
                                                  in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let directory = support.appendingPathComponent(AppIdentity.bundleIdentifier,
                                                       isDirectory: true)
        try FileManager.default.createDirectory(at: directory,
                                                withIntermediateDirectories: true)
        return directory.appendingPathComponent("history.sqlite3")
    }

    // MARK: - Samples

    func append(snapshot: UsageSnapshot) throws {
        try append(samples: snapshot.samples())
    }

    func append(samples: [ActivitySample]) throws {
        guard !samples.isEmpty else { return }
        try database.transaction {
            for sample in samples {
                try database.run(
                    """
                    INSERT OR IGNORE INTO samples
                      (ts, provider, label, used_pct, resets_at, approximate)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    [.double(sample.timestamp.timeIntervalSince1970),
                     .text(sample.provider.rawValue),
                     .text(sample.label),
                     .double(sample.usedPercent),
                     // The column is NOT NULL, so "no reset time" is stored as 0
                     // and mapped back to nil on read.
                     .double(sample.resetsAt?.timeIntervalSince1970 ?? 0),
                     .bool(sample.label.hasPrefix("~"))]
                )
            }
        }
    }

    /// Oldest first, which is what every rate calculation expects.
    func samples(provider: ProviderID? = nil, label: String? = nil,
                 since: Date? = nil) throws -> [ActivitySample] {
        var conditions: [String] = []
        var parameters: [SQLiteValue] = []
        if let provider {
            conditions.append("provider = ?")
            parameters.append(.text(provider.rawValue))
        }
        if let label {
            conditions.append("label = ?")
            parameters.append(.text(label))
        }
        if let since {
            conditions.append("ts >= ?")
            parameters.append(.double(since.timeIntervalSince1970))
        }
        let including = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")

        return try database.query(
            """
            SELECT ts, provider, label, used_pct, resets_at
              FROM samples \(including)
             ORDER BY ts ASC, provider ASC, label ASC
            """,
            parameters
        ) { row in
            let resetsAt = row.double(4)
            return ActivitySample(
                timestamp: Date(timeIntervalSince1970: row.double(0)),
                provider: ProviderID(caseInsensitive: row.string(1)) ?? .claude,
                label: row.string(2),
                usedPercent: row.double(3),
                resetsAt: resetsAt == 0 ? nil : Date(timeIntervalSince1970: resetsAt)
            )
        }
    }

    func pruneSamples(olderThan cutoff: Date) throws {
        try database.run("DELETE FROM samples WHERE ts < ?",
                         [.double(cutoff.timeIntervalSince1970)])
    }

    // MARK: - Activity attribution

    /// Replaces all aggregate categories for every submitted interval/window.
    /// No transcript content, prompts, tool payloads, or session lines are
    /// accepted or persisted here.
    func replaceActivityAttribution(_ slices: [ActivityAttributionSlice]) throws {
        let groups = Dictionary(grouping: slices) { slice in
            ActivityIntervalIdentity(start: slice.intervalStart,
                                     end: slice.intervalEnd,
                                     window: slice.window)
        }
        guard !groups.isEmpty else { return }

        try database.transaction {
            for (identity, replacements) in groups {
                try database.run(
                    """
                    DELETE FROM activity_attribution
                     WHERE interval_start = ? AND interval_end = ?
                       AND provider = ? AND label = ? AND resets_at = ?
                    """,
                    identity.parameters)

                for slice in replacements where slice.quotaDelta.isFinite
                                                && slice.quotaDelta >= 0 {
                    try database.run(
                        """
                        INSERT INTO activity_attribution
                          (interval_start, interval_end, provider, label, resets_at,
                           category, quota_delta, confidence)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        identity.parameters + [
                            .text(slice.category.rawValue),
                            .double(slice.quotaDelta),
                            .text(slice.confidence.rawValue),
                        ])
                }
            }
        }
    }

    /// Aggregate-only rows, oldest interval first, for one provider window.
    func activityAttribution(provider: ProviderID, label: String,
                             resetsAt: Date?) throws -> [ActivityAttributionSlice] {
        let reset = resetsAt?.timeIntervalSince1970 ?? 0
        return try database.query(
            """
            SELECT interval_start, interval_end, category, quota_delta, confidence
              FROM activity_attribution
             WHERE provider = ? AND label = ? AND resets_at = ?
             ORDER BY interval_start ASC, interval_end ASC, category ASC
            """,
            [.text(provider.rawValue), .text(label), .double(reset)]
        ) { row in
            ActivityAttributionSlice(
                intervalStart: Date(timeIntervalSince1970: row.double(0)),
                intervalEnd: Date(timeIntervalSince1970: row.double(1)),
                window: ActivityWindowKey(provider: provider, label: label,
                                          resetsAt: resetsAt),
                category: ActivityCategory(rawValue: row.string(2)) ?? .unclassified,
                quotaDelta: row.double(3),
                confidence: ActivityConfidence(rawValue: row.string(4)) ?? .unclassified)
        }
    }

    func latestActivityAttributionEnd(provider: ProviderID) throws -> Date? {
        let values = try database.query(
            "SELECT MAX(interval_end) FROM activity_attribution WHERE provider = ?",
            [.text(provider.rawValue)]) { row in row.double(0) }
        guard let epoch = values.first, epoch > 0 else { return nil }
        return Date(timeIntervalSince1970: epoch)
    }

    func clearActivityAttribution() throws {
        try database.execute("DELETE FROM activity_attribution")
    }

    func pruneActivityAttribution(olderThan cutoff: Date) throws {
        try database.run("DELETE FROM activity_attribution WHERE interval_end < ?",
                         [.double(cutoff.timeIntervalSince1970)])
    }

    // MARK: - Completed periods

    func upsertCompletedPeriod(provider: ProviderID, label: String,
                               period: CompletedPeriod) throws {
        try database.transaction {
            try database.run(
                """
                INSERT INTO completed_periods (provider, label, period_end, peak)
                VALUES (?, ?, ?, ?)
                ON CONFLICT (provider, label, period_end)
                DO UPDATE SET peak = excluded.peak
                """,
                [.text(provider.rawValue), .text(label),
                 .double(period.end?.timeIntervalSince1970 ?? 0),
                 .double(period.peak)]
            )
            // Keep only the newest periods, per provider *and* window, so one
            // busy window cannot evict another's history.
            try database.run(
                """
                DELETE FROM completed_periods
                 WHERE provider = ? AND label = ?
                   AND period_end NOT IN (
                       SELECT period_end FROM completed_periods
                        WHERE provider = ? AND label = ?
                        ORDER BY period_end DESC LIMIT ?)
                """,
                [.text(provider.rawValue), .text(label),
                 .text(provider.rawValue), .text(label),
                 .integer(Int64(SubscriptionEngine.periodCap))]
            )
        }
    }

    /// Oldest first. `limit` keeps the most recent N.
    func completedPeriods(provider: ProviderID, label: String,
                          limit: Int? = nil) throws -> [CompletedPeriod] {
        let sql: String
        var parameters: [SQLiteValue] = [.text(provider.rawValue), .text(label)]
        if let limit {
            sql = """
                SELECT period_end, peak FROM (
                    SELECT period_end, peak FROM completed_periods
                     WHERE provider = ? AND label = ?
                     ORDER BY period_end DESC LIMIT ?
                ) ORDER BY period_end ASC
                """
            parameters.append(.integer(Int64(limit)))
        } else {
            sql = """
                SELECT period_end, peak FROM completed_periods
                 WHERE provider = ? AND label = ?
                 ORDER BY period_end ASC
                """
        }
        return try database.query(sql, parameters) { row in
            let end = row.double(0)
            return CompletedPeriod(end: end == 0 ? nil : Date(timeIntervalSince1970: end),
                                   peak: row.double(1))
        }
    }

    // MARK: - Metadata

    func metadata(_ key: String) throws -> String? {
        try database.query("SELECT value FROM metadata WHERE key = ?",
                           [.text(key)]) { $0.string(0) }.first
    }

    func setMetadata(_ key: String, value: String) throws {
        try database.run(
            """
            INSERT INTO metadata (key, value) VALUES (?, ?)
            ON CONFLICT (key) DO UPDATE SET value = excluded.value
            """,
            [.text(key), .text(value)]
        )
    }

    private struct ActivityIntervalIdentity: Hashable {
        let start: Date
        let end: Date
        let window: ActivityWindowKey

        var parameters: [SQLiteValue] {
            [.double(start.timeIntervalSince1970),
             .double(end.timeIntervalSince1970),
             .text(window.provider.rawValue),
             .text(window.label),
             .double(window.resetsAt?.timeIntervalSince1970 ?? 0)]
        }
    }
}
