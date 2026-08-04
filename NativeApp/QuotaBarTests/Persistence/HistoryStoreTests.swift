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
}
