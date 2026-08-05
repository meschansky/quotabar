import Foundation

enum HistoryStoreError: Error, Equatable {
    /// A `PersistedSpikeEvent` carried a non-finite or negative numeric
    /// field. Rejected before any SQLite statement runs.
    case invalidSpikeEvent
}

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

        CREATE TABLE IF NOT EXISTS spike_events (
          event_id TEXT PRIMARY KEY,
          provider TEXT NOT NULL,
          label TEXT NOT NULL,
          resets_at REAL NOT NULL DEFAULT 0,
          started_at REAL NOT NULL,
          last_seen_at REAL NOT NULL,
          ended_at REAL,
          observed_rate REAL NOT NULL,
          baseline_median_rate REAL NOT NULL,
          baseline_p90_rate REAL NOT NULL,
          multiplier REAL NOT NULL,
          consumed_percent REAL NOT NULL,
          phase TEXT NOT NULL,
          user_action TEXT NOT NULL,
          remind_at REAL
        );

        CREATE INDEX IF NOT EXISTS spike_events_by_window
          ON spike_events (provider, label, resets_at, last_seen_at);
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
                // INVARIANT: the key carries the caller's live `resetsAt`, never
                // a value decoded from `resets_at`. `resets_at` is matched in SQL
                // but deliberately not selected — a live `Date` does not survive
                // a `timeIntervalSince1970` round trip as an equal value (about
                // half do not; the reference-date/epoch offset rounds), and
                // `ActivityAttributionEngine.reconcile` compares these keys
                // against one built from the live snapshot. Decoding the column
                // here would make every comparison fail for half of all real
                // windows, silently, with no error and no rows.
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

    // MARK: - Spike Guard events

    /// Inserts or, keyed on `event_id`, updates one aggregate spike event.
    /// Rejects any non-finite or negative numeric field before opening a
    /// transaction — an invalid call writes nothing and leaves any existing
    /// row for this `event_id` untouched.
    func upsertSpikeEvent(_ event: PersistedSpikeEvent) throws {
        let numbers = [event.observedRate, event.baselineMedianRate, event.baselineP90Rate,
                       event.multiplier, event.consumedPercent]
        guard numbers.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw HistoryStoreError.invalidSpikeEvent
        }
        try database.run(
            """
            INSERT INTO spike_events
              (event_id, provider, label, resets_at, started_at, last_seen_at, ended_at,
               observed_rate, baseline_median_rate, baseline_p90_rate, multiplier,
               consumed_percent, phase, user_action, remind_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT (event_id) DO UPDATE SET
              provider = excluded.provider, label = excluded.label,
              resets_at = excluded.resets_at, started_at = excluded.started_at,
              last_seen_at = excluded.last_seen_at, ended_at = excluded.ended_at,
              observed_rate = excluded.observed_rate,
              baseline_median_rate = excluded.baseline_median_rate,
              baseline_p90_rate = excluded.baseline_p90_rate,
              multiplier = excluded.multiplier, consumed_percent = excluded.consumed_percent,
              phase = excluded.phase, user_action = excluded.user_action,
              remind_at = excluded.remind_at
            """,
            [.text(event.eventID.uuidString), .text(event.key.provider.rawValue),
             .text(event.key.label),
             // The column is NOT NULL, so "no reset time" is stored as 0
             // and mapped back to nil on read — same convention as `samples`.
             .double(event.key.resetsAt?.timeIntervalSince1970 ?? 0),
             .double(event.startedAt.timeIntervalSince1970),
             .double(event.lastSeenAt.timeIntervalSince1970),
             .date(event.endedAt),
             .double(event.observedRate), .double(event.baselineMedianRate),
             .double(event.baselineP90Rate), .double(event.multiplier),
             .double(event.consumedPercent), .text(event.phase.rawValue),
             .text(event.userAction.rawValue), .date(event.remindAt)]
        )
    }

    /// Every event still open, oldest `started_at` first.
    func activeSpikeEvents() throws -> [PersistedSpikeEvent] {
        try database.query(
            """
            SELECT event_id, provider, label, resets_at, started_at, last_seen_at, ended_at,
                   observed_rate, baseline_median_rate, baseline_p90_rate, multiplier,
                   consumed_percent, phase, user_action, remind_at
              FROM spike_events
             WHERE ended_at IS NULL
             ORDER BY started_at ASC
            """
        ) { row in
            let resetsAt = row.double(3)
            return PersistedSpikeEvent(
                eventID: UUID(uuidString: row.string(0)) ?? UUID(),
                key: SpikeWindowKey(
                    provider: ProviderID(caseInsensitive: row.string(1)) ?? .claude,
                    label: row.string(2),
                    resetsAt: resetsAt == 0 ? nil : Date(timeIntervalSince1970: resetsAt)),
                startedAt: Date(timeIntervalSince1970: row.double(4)),
                lastSeenAt: Date(timeIntervalSince1970: row.double(5)),
                endedAt: row.isNull(6) ? nil : Date(timeIntervalSince1970: row.double(6)),
                observedRate: row.double(7),
                baselineMedianRate: row.double(8),
                baselineP90Rate: row.double(9),
                multiplier: row.double(10),
                consumedPercent: row.double(11),
                phase: SpikeGuardPhase(rawValue: row.string(12)) ?? .unavailable,
                userAction: SpikeGuardUserAction(rawValue: row.string(13)) ?? .none,
                remindAt: row.isNull(14) ? nil : Date(timeIntervalSince1970: row.double(14)))
        }
    }

    /// Records the user's response to one event without touching its
    /// measured fields.
    func setSpikeEventAction(eventID: UUID, action: SpikeGuardUserAction,
                             remindAt: Date?) throws {
        try database.run(
            "UPDATE spike_events SET user_action = ?, remind_at = ? WHERE event_id = ?",
            [.text(action.rawValue), .date(remindAt), .text(eventID.uuidString)])
    }

    /// Marks one event closed so it drops out of `activeSpikeEvents()`.
    func endSpikeEvent(eventID: UUID, endedAt: Date) throws {
        try database.run("UPDATE spike_events SET ended_at = ? WHERE event_id = ?",
                         [.date(endedAt), .text(eventID.uuidString)])
    }

    func clearSpikeEvents() throws {
        try database.execute("DELETE FROM spike_events")
    }

    func pruneSpikeEvents(olderThan cutoff: Date) throws {
        try database.run("DELETE FROM spike_events WHERE last_seen_at < ?",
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
