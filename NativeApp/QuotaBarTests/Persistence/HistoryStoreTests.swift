import XCTest
@testable import QuotaBar

final class HistoryStoreTests: XCTestCase {

    private func makeStore() throws -> HistoryStore {
        try HistoryStore(database: SQLiteDatabase(path: ":memory:"))
    }

    private func sample(_ ts: TimeInterval, _ provider: ProviderID = .claude,
                        _ label: String = "5h", pct: Double = 10,
                        reset: TimeInterval? = 9_000,
                        approximate: Bool = false) -> ActivitySample {
        ActivitySample(timestamp: Date(timeIntervalSince1970: ts), provider: provider,
                       label: label, usedPercent: pct,
                       resetsAt: reset.map { Date(timeIntervalSince1970: $0) })
    }

    private func slice(_ category: ActivityCategory, delta: Double,
                       start: TimeInterval = 100, end: TimeInterval = 200,
                       provider: ProviderID = .claude, label: String = "5h",
                       reset: TimeInterval? = 9_000,
                       confidence: ActivityConfidence = .high) -> ActivityAttributionSlice {
        ActivityAttributionSlice(
            intervalStart: Date(timeIntervalSince1970: start),
            intervalEnd: Date(timeIntervalSince1970: end),
            window: ActivityWindowKey(
                provider: provider,
                label: label,
                resetsAt: reset.map { Date(timeIntervalSince1970: $0) }),
            category: category,
            quotaDelta: delta,
            confidence: confidence)
    }

    // MARK: - Spike Guard event fixtures

    /// Tracks the path handed out by `temporaryStore()` so `sqliteColumns`
    /// can open its own connection to inspect the live schema.
    private var temporaryStoreURL: URL?

    private func temporaryStore() throws -> HistoryStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-store-spike-schema-\(UUID().uuidString).sqlite3")
        temporaryStoreURL = url
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return try HistoryStore(path: url.path)
    }

    /// Reads the real column list back from SQLite rather than trusting a
    /// hard-coded copy of the CREATE statement under test.
    private func sqliteColumns(table: String) throws -> [String] {
        guard let url = temporaryStoreURL else { return [] }
        let database = try SQLiteDatabase(path: url.path)
        return try database.query("PRAGMA table_info(\(table))") { row in row.string(1) }
    }

    private func spikeEvent(
        id: UUID = UUID(), provider: ProviderID = .claude, label: String = "5h",
        reset: TimeInterval? = 9_000, startedAt: TimeInterval = 100,
        lastSeenAt: TimeInterval = 200, endedAt: TimeInterval? = nil,
        observedRate: Double = 5, baselineMedianRate: Double = 1, baselineP90Rate: Double = 2,
        multiplier: Double = 5, consumedPercent: Double = 10,
        phase: SpikeGuardPhase = .active, userAction: SpikeGuardUserAction = .none,
        remindAt: TimeInterval? = nil
    ) -> PersistedSpikeEvent {
        PersistedSpikeEvent(
            eventID: id,
            key: SpikeWindowKey(provider: provider, label: label,
                                resetsAt: reset.map { Date(timeIntervalSince1970: $0) }),
            startedAt: Date(timeIntervalSince1970: startedAt),
            lastSeenAt: Date(timeIntervalSince1970: lastSeenAt),
            endedAt: endedAt.map { Date(timeIntervalSince1970: $0) },
            observedRate: observedRate, baselineMedianRate: baselineMedianRate,
            baselineP90Rate: baselineP90Rate, multiplier: multiplier,
            consumedPercent: consumedPercent, phase: phase, userAction: userAction,
            remindAt: remindAt.map { Date(timeIntervalSince1970: $0) })
    }

    /// A sample, an activity attribution row, and a spike event — used to
    /// prove opt-out clearing of one kind never touches the others.
    private func seedAllThreeKinds(_ store: HistoryStore) async throws {
        try await store.append(samples: [sample(100)])
        try await store.replaceActivityAttribution([slice(.buildEdit, delta: 2)])
        try await store.upsertSpikeEvent(spikeEvent())
    }

    // MARK: - Appending

    func testAppendingTheSameReadingTwiceKeepsOneRow() async throws {
        let store = try makeStore()
        try await store.append(samples: [sample(100)])
        try await store.append(samples: [sample(100)])
        let rows = try await store.samples()
        XCTAssertEqual(rows.count, 1)
    }

    // A refresh that lands in the same second but on a new period is a real
    // second reading, not a duplicate.
    func testTheSameTimestampInANewPeriodIsADistinctRow() async throws {
        let store = try makeStore()
        try await store.append(samples: [sample(100, reset: 9_000),
                                         sample(100, reset: 99_000)])
        let samples = try await store.samples()
        XCTAssertEqual(samples.count, 2)
    }

    func testOnlyUsableSnapshotsAreRecorded() async throws {
        let store = try makeStore()
        let broken = UsageSnapshot(provider: .grok, windows: [], status: .error,
                                   detail: "boom",
                                   fetchedAt: Date(timeIntervalSince1970: 100))
        try await store.append(snapshot: broken)
        let emptySamples = try await store.samples()
        XCTAssertTrue(emptySamples.isEmpty)

        let good = UsageSnapshot(
            provider: .claude,
            windows: [UsageWindow(label: "5h", usedPercent: 40,
                                  resetsAt: Date(timeIntervalSince1970: 9_000),
                                  approximate: false),
                      UsageWindow(label: "week", usedPercent: 10, resetsAt: nil,
                                  approximate: false)],
            status: .ok, fetchedAt: Date(timeIntervalSince1970: 100))
        try await store.append(snapshot: good)
        let samples = try await store.samples()
        XCTAssertEqual(samples.count, 2)
    }

    // MARK: - Querying

    func testSamplesFilterByProviderAndLabelOldestFirst() async throws {
        let store = try makeStore()
        try await store.append(samples: [
            sample(300, .claude, "5h"), sample(100, .claude, "5h"),
            sample(200, .claude, "week"), sample(150, .codex, "5h"),
        ])
        let claudeFiveHour = try await store.samples(provider: .claude, label: "5h")
        XCTAssertEqual(claudeFiveHour.map(\.timestamp.timeIntervalSince1970), [100, 300])

        let everything = try await store.samples()
        XCTAssertEqual(everything.count, 4)
        XCTAssertEqual(everything.map(\.timestamp.timeIntervalSince1970),
                       [100, 150, 200, 300], "oldest first")
    }

    func testSamplesCanBeLimitedToARecentWindow() async throws {
        let store = try makeStore()
        try await store.append(samples: [sample(100), sample(500), sample(900)])
        let recent = try await store.samples(since: Date(timeIntervalSince1970: 500))
        XCTAssertEqual(recent.map(\.timestamp.timeIntervalSince1970), [500, 900])
    }

    func testAMissingResetTimeRoundTrips() async throws {
        let store = try makeStore()
        try await store.append(samples: [sample(100, reset: nil)])
        let samples = try await store.samples()
        XCTAssertNil(samples.first?.resetsAt)
    }

    func testStoredValuesRoundTripExactly() async throws {
        let store = try makeStore()
        let original = sample(1_785_715_200, .gemini, "~day", pct: 41.5,
                              reset: 1_785_722_400)
        try await store.append(samples: [original])
        let samples = try await store.samples()
        XCTAssertEqual(samples.first, original)
    }

    // MARK: - Pruning

    func testPruningRemovesOnlyOldSamples() async throws {
        let store = try makeStore()
        let now = Date(timeIntervalSince1970: 15 * 86_400.0)
        try await store.append(samples: [
            sample(0),                       // 15 days old
            sample(2 * 86_400.0),              // 13 days old
            sample(14 * 86_400.0),             // 1 day old
        ])
        try await store.pruneSamples(olderThan: now.addingTimeInterval(-14 * 86_400.0))
        let samples = try await store.samples()
        let expected: [TimeInterval] = [2 * 86_400.0, 14 * 86_400.0]
        XCTAssertEqual(samples.map(\.timestamp.timeIntervalSince1970), expected)
    }

    // The whole point of keeping period peaks separately: they outlive the raw
    // samples they were derived from, so a verdict sharpens over months.
    func testCompletedPeriodsSurvivePruning() async throws {
        let store = try makeStore()
        try await store.append(samples: [sample(0)])
        try await store.upsertCompletedPeriod(provider: .claude, label: "week",
                                              period: CompletedPeriod(
                                                end: Date(timeIntervalSince1970: 0),
                                                peak: 88))
        try await store.pruneSamples(olderThan: Date(timeIntervalSince1970: 86_400))
        let samples = try await store.samples()
        XCTAssertTrue(samples.isEmpty)
        let periods = try await store.completedPeriods(provider: .claude,
                                                       label: "week")
        XCTAssertEqual(periods.count, 1)
    }

    func testCompletedPeriodsAreCappedPerProviderAndWindow() async throws {
        let store = try makeStore()
        for index in 0..<70 {
            try await store.upsertCompletedPeriod(
                provider: .claude, label: "week",
                period: CompletedPeriod(end: Date(timeIntervalSince1970:
                                                    Double(index) * 604_800.0),
                                        peak: Double(index)))
        }
        // A different window must not be squeezed out by the first one's cap.
        try await store.upsertCompletedPeriod(
            provider: .claude, label: "5h",
            period: CompletedPeriod(end: Date(timeIntervalSince1970: 0), peak: 5))

        let week = try await store.completedPeriods(provider: .claude, label: "week")
        XCTAssertEqual(week.count, SubscriptionEngine.periodCap)
        XCTAssertEqual(week.first?.peak, 10, "the oldest periods are dropped")
        XCTAssertEqual(week.last?.peak, 69)
        let fiveHour = try await store.completedPeriods(provider: .claude,
                                                        label: "5h")
        XCTAssertEqual(fiveHour.count, 1)
    }

    func testUpsertingTheSamePeriodUpdatesItsPeak() async throws {
        let store = try makeStore()
        let end = Date(timeIntervalSince1970: 604_800)
        try await store.upsertCompletedPeriod(provider: .grok, label: "week",
                                              period: CompletedPeriod(end: end, peak: 40))
        try await store.upsertCompletedPeriod(provider: .grok, label: "week",
                                              period: CompletedPeriod(end: end, peak: 55))
        let periods = try await store.completedPeriods(provider: .grok, label: "week")
        XCTAssertEqual(periods.count, 1)
        XCTAssertEqual(periods.first?.peak, 55)
    }

    func testMetadataRoundTrips() async throws {
        let store = try makeStore()
        let missing = try await store.metadata("missing")
        XCTAssertNil(missing)
        try await store.setMetadata("legacy-import-v1", value: "done")
        let stored = try await store.metadata("legacy-import-v1")
        XCTAssertEqual(stored, "done")
    }

    // MARK: - Activity attribution

    // Catches an interval replacement that inserts new rows without first
    // deleting the categories computed by the previous attribution pass.
    func testReplacingAnIntervalCannotDoubleCountOrLeaveOldCategory() async throws {
        let store = try makeStore()
        let reset = Date(timeIntervalSince1970: 9_000)
        try await store.replaceActivityAttribution([
            slice(.buildEdit, delta: 2),
            slice(.debugTest, delta: 1),
        ])
        try await store.replaceActivityAttribution([
            slice(.planDesign, delta: 3),
        ])

        let rows = try await store.activityAttribution(
            provider: .claude, label: "5h", resetsAt: reset)
        XCTAssertEqual(rows.map(\.category), [.planDesign])
        XCTAssertEqual(rows.map(\.quotaDelta), [3])
        XCTAssertEqual(rows.map(\.confidence), [.high])
    }

    // Catches a failed replacement exposing a deleted or partially inserted
    // interval instead of rolling its original aggregate rows back atomically.
    func testFailedIntervalReplacementRollsBackRowsDeletedBeforeTheFailure() async throws {
        let store = try makeStore()
        let prior = [
            slice(.buildEdit, delta: 2),
            slice(.debugTest, delta: 1),
        ]
        try await store.replaceActivityAttribution(prior)

        do {
            try await store.replaceActivityAttribution([
                slice(.planDesign, delta: 3),
                // The second identical category violates the table's primary
                // key after the delete and after the first insert succeeds.
                slice(.planDesign, delta: 4),
            ])
            XCTFail("Expected the duplicate category insert to fail")
        } catch {
            // The error itself is surfaced by SQLite; the durable-state
            // assertion below is the behavior this regression protects.
        }

        let rows = try await store.activityAttribution(
            provider: .claude, label: "5h",
            resetsAt: Date(timeIntervalSince1970: 9_000))
        XCTAssertEqual(rows, prior)
    }

    // Catches a replacement delete that matches only timestamps and therefore
    // erases another provider, label, or reset generation sharing the interval.
    func testReplacingOneExactIntervalIdentityLeavesOtherWindowsUntouched() async throws {
        let store = try makeStore()
        let target = slice(.buildEdit, delta: 1)
        let otherProvider = slice(.debugTest, delta: 2, provider: .codex)
        let otherLabel = slice(.reviewExplain, delta: 3, label: "week")
        let otherReset = slice(.researchExplore, delta: 4, reset: 10_000)
        try await store.replaceActivityAttribution([
            target, otherProvider, otherLabel, otherReset,
        ])

        let replacement = slice(.planDesign, delta: 5)
        try await store.replaceActivityAttribution([replacement])

        let targetRows = try await store.activityAttribution(
            provider: .claude, label: "5h",
            resetsAt: Date(timeIntervalSince1970: 9_000))
        let providerRows = try await store.activityAttribution(
            provider: .codex, label: "5h",
            resetsAt: Date(timeIntervalSince1970: 9_000))
        let labelRows = try await store.activityAttribution(
            provider: .claude, label: "week",
            resetsAt: Date(timeIntervalSince1970: 9_000))
        let resetRows = try await store.activityAttribution(
            provider: .claude, label: "5h",
            resetsAt: Date(timeIntervalSince1970: 10_000))
        XCTAssertEqual(targetRows, [replacement])
        XCTAssertEqual(providerRows, [otherProvider])
        XCTAssertEqual(labelRows, [otherLabel])
        XCTAssertEqual(resetRows, [otherReset])
    }

    // Catches an incomplete persistence mapping that loses the interval/window
    // identity or changes a valid aggregate during SQLite round-trip.
    /// Pins the invariant on `activityAttribution`: the returned
    /// `ActivityWindowKey` must carry the caller's live `resetsAt`, never a
    /// value decoded from the `resets_at` column. A live `Date` does not
    /// survive a `timeIntervalSince1970` round trip as an equal value — about
    /// half do not — and `ActivityAttributionEngine.reconcile` compares these
    /// keys against one built from the live snapshot. Decoding the column
    /// would return zero rows for half of all real windows with no error.
    ///
    /// The column is selected by no query, which reads like dead code; this
    /// test is what fails if someone "tidies" it back in.
    func testActivityAttributionKeyUsesTheLiveResetTimeNotTheStoredColumn()
        async throws {
        let live = Self.resetThatDoesNotSurviveStorage
        XCTAssertNotEqual(Date(timeIntervalSince1970: live.timeIntervalSince1970), live,
                          "this fixture must be one of the reset times that does not round-trip")
        let store = try makeStore()
        try await store.replaceActivityAttribution([
            ActivityAttributionSlice(
                intervalStart: Date(timeIntervalSince1970: 100),
                intervalEnd: Date(timeIntervalSince1970: 200),
                window: ActivityWindowKey(provider: .claude, label: "5h", resetsAt: live),
                category: .buildEdit, quotaDelta: 3, confidence: .high),
        ])

        let rows = try await store.activityAttribution(provider: .claude, label: "5h",
                                                       resetsAt: live)

        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.window,
                       ActivityWindowKey(provider: .claude, label: "5h", resetsAt: live),
                       "reconcile compares this key against one built from the live snapshot")
    }

    /// A reset time that does not come back from a `timeIntervalSince1970`
    /// round trip as an equal value. Searched for rather than hard-coded, and
    /// anchored in 2026: the loss is a rounding artefact of the 978,307,200s
    /// offset between `Date`'s reference date and the Unix epoch, so it only
    /// appears at present-day magnitudes.
    private static let resetThatDoesNotSurviveStorage: Date = {
        let base = Date(timeIntervalSince1970: 1_785_715_200).timeIntervalSinceReferenceDate
        for step in 1...1_000 {
            let candidate = Date(timeIntervalSinceReferenceDate: base + Double(step) * 1e-7)
            if Date(timeIntervalSince1970: candidate.timeIntervalSince1970) != candidate {
                return candidate
            }
        }
        return Date(timeIntervalSinceReferenceDate: base)
    }()

    func testActivityAttributionRoundTripsAggregateFields() async throws {
        let store = try makeStore()
        let original = slice(.reviewExplain, delta: 2.75, start: 100, end: 250,
                             provider: .gemini, label: "day", reset: nil,
                             confidence: .medium)
        try await store.replaceActivityAttribution([original])

        let rows = try await store.activityAttribution(
            provider: .gemini, label: "day", resetsAt: nil)
        XCTAssertEqual(rows, [original])
    }

    // Catches opt-out clearing that accidentally deletes usage samples along
    // with aggregate activity rows.
    func testClearingActivityAttributionLeavesSamplesIntact() async throws {
        let store = try makeStore()
        try await store.append(samples: [sample(100)])
        try await store.replaceActivityAttribution([slice(.buildEdit, delta: 2)])

        try await store.clearActivityAttribution()

        let activity = try await store.activityAttribution(
            provider: .claude, label: "5h",
            resetsAt: Date(timeIntervalSince1970: 9_000))
        let samples = try await store.samples()
        XCTAssertTrue(activity.isEmpty)
        XCTAssertEqual(samples.count, 1)
    }

    // Catches retention that targets the wrong table or treats the cutoff as
    // inclusive, which would discard an interval ending exactly at the cutoff.
    func testPruningActivityAttributionRemovesOldRowsWithoutDeletingRecentSamples() async throws {
        let store = try makeStore()
        try await store.append(samples: [sample(50), sample(250)])
        try await store.replaceActivityAttribution([
            slice(.buildEdit, delta: 1, start: 0, end: 99),
            slice(.debugTest, delta: 2, start: 100, end: 100),
            slice(.planDesign, delta: 3, start: 101, end: 200),
        ])

        try await store.pruneActivityAttribution(olderThan: Date(timeIntervalSince1970: 100))

        let activity = try await store.activityAttribution(
            provider: .claude, label: "5h",
            resetsAt: Date(timeIntervalSince1970: 9_000))
        let samples = try await store.samples()
        XCTAssertEqual(activity.map(\.category), [.debugTest, .planDesign])
        XCTAssertEqual(samples.map(\.timestamp.timeIntervalSince1970), [50, 250])
    }

    // Catches a cursor query that returns an arbitrary window or ignores the
    // provider filter, causing future attribution scans to skip work.
    func testLatestActivityAttributionEndIsScopedToProvider() async throws {
        let store = try makeStore()
        try await store.replaceActivityAttribution([
            slice(.buildEdit, delta: 1, end: 200, provider: .claude),
            slice(.debugTest, delta: 1, end: 300, provider: .claude, label: "week"),
            slice(.planDesign, delta: 1, end: 400, provider: .codex),
        ])

        let claudeEnd = try await store.latestActivityAttributionEnd(provider: .claude)
        let grokEnd = try await store.latestActivityAttributionEnd(provider: .grok)
        XCTAssertEqual(claudeEnd, Date(timeIntervalSince1970: 300))
        XCTAssertNil(grokEnd)
    }

    // Catches invalid deltas being stored or leaving stale categories behind
    // when an attribution pass produces no valid aggregate for its interval.
    func testReplacingAnIntervalWithInvalidDeltasClearsItsPriorRows() async throws {
        let store = try makeStore()
        try await store.replaceActivityAttribution([slice(.buildEdit, delta: 2)])
        try await store.replaceActivityAttribution([slice(.debugTest, delta: .infinity)])

        let rows = try await store.activityAttribution(
            provider: .claude, label: "5h",
            resetsAt: Date(timeIntervalSince1970: 9_000))
        XCTAssertTrue(rows.isEmpty)
    }

    // Catches forward-incompatible enum values being mislabelled as a named
    // user activity rather than honestly presented as unclassified.
    func testUnknownPersistedActivityValuesDecodeAsUnclassified() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-store-unknown-enum-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: url) }

        let store = try HistoryStore(path: url.path)
        let database = try SQLiteDatabase(path: url.path)
        try database.run(
            """
            INSERT INTO activity_attribution
              (interval_start, interval_end, provider, label, resets_at,
               category, quota_delta, confidence)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.double(100), .double(200), .text(ProviderID.claude.rawValue), .text("5h"),
             .double(9_000), .text("future_category"), .double(2),
             .text("future_confidence")])

        let rows = try await store.activityAttribution(
            provider: .claude, label: "5h",
            resetsAt: Date(timeIntervalSince1970: 9_000))
        XCTAssertEqual(rows.map(\.category), [.unclassified])
        XCTAssertEqual(rows.map(\.confidence), [.unclassified])
    }

    // Catches a schema change that works only on fresh databases rather than
    // safely adding the attribution table to an existing history database.
    func testActivityAttributionSchemaMigratesExistingHistoryDatabase() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-store-migration-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: url) }

        let database = try SQLiteDatabase(path: url.path)
        try database.execute("""
            CREATE TABLE samples (
              ts REAL NOT NULL,
              provider TEXT NOT NULL,
              label TEXT NOT NULL,
              used_pct REAL NOT NULL,
              resets_at REAL NOT NULL DEFAULT 0,
              approximate INTEGER NOT NULL DEFAULT 0,
              PRIMARY KEY (ts, provider, label, resets_at)
            );
            """)
        let store = try HistoryStore(database: database)
        try await store.append(samples: [sample(100)])
        try await store.replaceActivityAttribution([slice(.researchExplore, delta: 4)])

        let samples = try await store.samples()
        let activity = try await store.activityAttribution(
            provider: .claude, label: "5h",
            resetsAt: Date(timeIntervalSince1970: 9_000))
        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(activity.map(\.category), [.researchExplore])
    }

    // MARK: - Spike Guard events

    // The most important test in this file: the table must never grow a
    // column that could carry a project, path, session, or transcript value.
    func testSpikeEventSchemaContainsOnlyAggregateColumns() async throws {
        let store = try temporaryStore()
        let columns = try sqliteColumns(table: "spike_events")
        XCTAssertEqual(Set(columns), Set([
            "event_id", "provider", "label", "resets_at", "started_at",
            "last_seen_at", "ended_at", "observed_rate", "baseline_median_rate",
            "baseline_p90_rate", "multiplier", "consumed_percent", "phase",
            "user_action", "remind_at",
        ]))
        for forbidden in ["project", "path", "session", "prompt", "response",
                          "tool", "transcript", "category"] {
            XCTAssertFalse(columns.contains { $0.localizedCaseInsensitiveContains(forbidden) })
        }
        _ = store
    }

    // Catches a schema change that works only on fresh databases rather than
    // safely adding spike_events to an existing history database on disk.
    func testSpikeEventSchemaMigratesExistingHistoryDatabase() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-store-spike-migration-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: url) }

        do {
            let database = try SQLiteDatabase(path: url.path)
            try database.execute("""
                CREATE TABLE samples (
                  ts REAL NOT NULL, provider TEXT NOT NULL, label TEXT NOT NULL,
                  used_pct REAL NOT NULL, resets_at REAL NOT NULL DEFAULT 0,
                  approximate INTEGER NOT NULL DEFAULT 0,
                  PRIMARY KEY (ts, provider, label, resets_at)
                );
                """)
            let store = try HistoryStore(database: database)
            try await store.append(samples: [sample(100)])
        }

        // Reopen against the same file: the additive schema must create
        // spike_events without disturbing the sample written above.
        let reopened = try HistoryStore(path: url.path)
        try await reopened.upsertSpikeEvent(spikeEvent())
        let samples = try await reopened.samples()
        let events = try await reopened.activeSpikeEvents()
        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(events.count, 1)
    }

    func testUpsertingTheSameSpikeEventTwiceUpdatesInPlace() async throws {
        let store = try makeStore()
        let id = UUID()
        try await store.upsertSpikeEvent(spikeEvent(id: id, observedRate: 5))
        try await store.upsertSpikeEvent(spikeEvent(id: id, observedRate: 9))
        let events = try await store.activeSpikeEvents()
        XCTAssertEqual(events.count, 1, "the second call updates in place, it does not duplicate")
        XCTAssertEqual(events.first?.observedRate, 9)
    }

    // Catches the resets_at/remind_at nil↔0 convention being inverted or
    // dropped — 0 must decode back to nil, not a literal 1970 epoch date.
    func testSpikeEventNilResetAndRemindAtRoundTrip() async throws {
        let store = try makeStore()
        try await store.upsertSpikeEvent(spikeEvent(reset: nil, remindAt: nil))
        let events = try await store.activeSpikeEvents()
        XCTAssertNil(events.first?.key.resetsAt)
        XCTAssertNil(events.first?.remindAt)
    }

    func testSettingSpikeEventActionUpdatesActionAndRemindAtOnly() async throws {
        let store = try makeStore()
        let id = UUID()
        try await store.upsertSpikeEvent(spikeEvent(id: id, observedRate: 5))
        try await store.setSpikeEventAction(eventID: id, action: .remind,
                                            remindAt: Date(timeIntervalSince1970: 500))
        let events = try await store.activeSpikeEvents()
        XCTAssertEqual(events.first?.userAction, .remind)
        XCTAssertEqual(events.first?.remindAt, Date(timeIntervalSince1970: 500))
        XCTAssertEqual(events.first?.observedRate, 5, "unrelated fields are untouched")
    }

    // Catches a write that collides two distinct windows onto one row instead
    // of keeping every provider/label/reset combination distinct.
    func testSpikeEventsAreIsolatedByProviderLabelAndReset() async throws {
        let store = try makeStore()
        let claude = spikeEvent(provider: .claude, label: "5h", reset: 9_000)
        let codex = spikeEvent(provider: .codex, label: "5h", reset: 9_000)
        let week = spikeEvent(provider: .claude, label: "week", reset: 9_000)
        let otherReset = spikeEvent(provider: .claude, label: "5h", reset: 10_000)
        for event in [claude, codex, week, otherReset] {
            try await store.upsertSpikeEvent(event)
        }
        let events = try await store.activeSpikeEvents()
        XCTAssertEqual(Set(events.map(\.key)),
                       Set([claude.key, codex.key, week.key, otherReset.key]))
    }

    func testEndingASpikeEventExcludesItFromActiveEvents() async throws {
        let store = try makeStore()
        let id = UUID()
        try await store.upsertSpikeEvent(spikeEvent(id: id))
        try await store.endSpikeEvent(eventID: id, endedAt: Date(timeIntervalSince1970: 999))
        let events = try await store.activeSpikeEvents()
        XCTAssertTrue(events.isEmpty)
    }

    func testPruningSpikeEventsRemovesRowsOlderThanLastSeenCutoff() async throws {
        let store = try makeStore()
        let old = spikeEvent(id: UUID(), lastSeenAt: 100)
        let atCutoff = spikeEvent(id: UUID(), lastSeenAt: 500)
        let recent = spikeEvent(id: UUID(), lastSeenAt: 1_000)
        try await store.upsertSpikeEvent(old)
        try await store.upsertSpikeEvent(atCutoff)
        try await store.upsertSpikeEvent(recent)
        try await store.pruneSpikeEvents(olderThan: Date(timeIntervalSince1970: 500))
        let events = try await store.activeSpikeEvents()
        XCTAssertEqual(Set(events.map(\.eventID)), Set([atCutoff.eventID, recent.eventID]),
                       "last_seen_at == cutoff survives under strict <")
    }

    // Catches an unvalidated write letting a NaN or negative number reach
    // SQLite, and confirms rejection never corrupts an already-persisted row.
    func testInvalidSpikeEventValuesAreRejectedAndLeaveExistingRowIntact() async throws {
        let store = try makeStore()
        let id = UUID()
        try await store.upsertSpikeEvent(spikeEvent(id: id, observedRate: 5))

        do {
            try await store.upsertSpikeEvent(spikeEvent(id: id, observedRate: .nan))
            XCTFail("Expected a non-finite observed rate to be rejected")
        } catch {
            // Expected — the durable-state assertions below are the point.
        }
        do {
            try await store.upsertSpikeEvent(spikeEvent(id: UUID(), consumedPercent: -1))
            XCTFail("Expected a negative consumed percent to be rejected")
        } catch {
            // Expected — the durable-state assertions below are the point.
        }

        let events = try await store.activeSpikeEvents()
        XCTAssertEqual(events.count, 1, "the invalid rows were never written")
        XCTAssertEqual(events.first?.observedRate, 5, "the existing row was not corrupted")
    }

    // Catches a partial write surviving a mid-transaction SQLite failure
    // instead of the whole transaction rolling back atomically.
    func testForcedConstraintFailureRollsBackWithoutCorruptingAnExistingSpikeEvent() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-store-spike-rollback-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: url) }

        let store = try HistoryStore(path: url.path)
        let id = UUID()
        try await store.upsertSpikeEvent(spikeEvent(id: id, lastSeenAt: 200, observedRate: 5))

        let raw = try SQLiteDatabase(path: url.path)
        do {
            try raw.transaction {
                try raw.run("UPDATE spike_events SET last_seen_at = 777 WHERE event_id = ?",
                            [.text(id.uuidString)])
                // A genuine constraint failure: event_id is the table's
                // primary key, and a plain INSERT (not an upsert) collides.
                try raw.run(
                    """
                    INSERT INTO spike_events
                      (event_id, provider, label, resets_at, started_at, last_seen_at,
                       observed_rate, baseline_median_rate, baseline_p90_rate, multiplier,
                       consumed_percent, phase, user_action)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    [.text(id.uuidString), .text("claude"), .text("5h"), .double(9_000),
                     .double(0), .double(0), .double(1), .double(1), .double(1),
                     .double(1), .double(1), .text("normal"), .text("none")])
            }
            XCTFail("Expected the duplicate primary key insert to fail")
        } catch {
            // Expected — the durable-state assertions below are the point.
        }

        let events = try await store.activeSpikeEvents()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.lastSeenAt, Date(timeIntervalSince1970: 200),
                       "the UPDATE inside the failed transaction was rolled back too")
    }

    // Catches forward-incompatible enum values being mislabelled as a named
    // phase or action rather than honestly presented as conservative defaults.
    func testUnknownSpikeEventPhaseAndActionDecodeToConservativeDefaults() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-store-spike-unknown-enum-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: url) }

        let store = try HistoryStore(path: url.path)
        let database = try SQLiteDatabase(path: url.path)
        try database.run(
            """
            INSERT INTO spike_events
              (event_id, provider, label, resets_at, started_at, last_seen_at,
               observed_rate, baseline_median_rate, baseline_p90_rate, multiplier,
               consumed_percent, phase, user_action)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.text(UUID().uuidString), .text(ProviderID.claude.rawValue), .text("5h"),
             .double(9_000), .double(0), .double(0), .double(1), .double(1), .double(1),
             .double(1), .double(1), .text("future_phase"), .text("future_action")])

        let events = try await store.activeSpikeEvents()
        XCTAssertEqual(events.map(\.phase), [.unavailable])
        XCTAssertEqual(events.map(\.userAction), [.none])
    }

    // Catches opt-out clearing of spike events accidentally deleting samples
    // or activity attribution rows along with them.
    func testClearingSpikeEventsDoesNotDeleteSamplesOrActivityAttribution() async throws {
        let store = try makeStore()
        try await seedAllThreeKinds(store)
        try await store.clearSpikeEvents()
        let events = try await store.activeSpikeEvents()
        let samples = try await store.samples()
        let activity = try await store.activityAttribution(
            provider: .claude, label: "5h", resetsAt: Date(timeIntervalSince1970: 9_000))
        XCTAssertTrue(events.isEmpty)
        XCTAssertFalse(samples.isEmpty)
        XCTAssertFalse(activity.isEmpty)
    }
}
