import XCTest
@testable import QuotaBar

/// The opt-in gate, the deletion path, and the isolation guarantee: activity
/// scanning is off until asked for, deleting removes every aggregate, and a
/// failing source never takes usage refresh or another provider down with it.
@MainActor
final class ActivityAttributionCoordinatorTests: XCTestCase {

    private let now = ISO8601.date(from: "2026-08-05T12:00:00Z")!

    // MARK: - Doubles

    /// Counts scans and resets without touching the filesystem, so "off means
    /// nothing was read" is provable rather than asserted.
    private actor FakeSource: ActivityEvidenceSource {
        nonisolated let provider: ProviderID
        private let batch: ActivityEvidenceBatch
        private(set) var scanCount = 0
        private(set) var resetCount = 0

        init(provider: ProviderID, batch: ActivityEvidenceBatch) {
            self.provider = provider
            self.batch = batch
        }

        func scan(home: URL, since: Date) async -> ActivityEvidenceBatch {
            scanCount += 1
            return batch
        }

        func reset() async { resetCount += 1 }

        func counts() -> (scans: Int, resets: Int) { (scanCount, resetCount) }
    }

    private func settings() -> SettingsStore {
        SettingsStore(defaults: UserDefaults(
            suiteName: "quotabar.activity.\(UUID().uuidString)")!)
    }

    private func snapshot(_ provider: ProviderID, used: Double,
                          label: String = "5h") -> UsageSnapshot {
        UsageSnapshot(provider: provider,
                      windows: [UsageWindow(label: label, usedPercent: used,
                                            resetsAt: now.addingTimeInterval(3_600),
                                            approximate: false)],
                      status: .ok, fetchedAt: now)
    }

    private func segment(_ provider: ProviderID, category: ActivityCategory,
                         start: TimeInterval, end: TimeInterval,
                         weight: Double? = nil) -> ActivitySegmentEvidence {
        ActivitySegmentEvidence(provider: provider,
                                startedAt: now.addingTimeInterval(start),
                                endedAt: now.addingTimeInterval(end),
                                category: category, confidence: .medium,
                                usageWeight: weight)
    }

    private func percent(_ breakdown: ActivityBreakdown,
                         _ category: ActivityCategory) throws -> Double {
        try XCTUnwrap(breakdown.rows.first { $0.category == category }).percent
    }

    private func coordinator(settings: SettingsStore, history: HistoryStore,
                             sources: [any ActivityEvidenceSource])
        -> ActivityAttributionCoordinator {
        ActivityAttributionCoordinator(
            sources: sources, history: history, settings: settings,
            home: FileManager.default.temporaryDirectory)
    }

    // MARK: - Consent

    func testEveryConsentIsOffByDefaultAndIndependent() {
        let settings = settings()

        XCTAssertFalse(settings.activityBreakdownEnabled)
        XCTAssertFalse(settings.sessionEvidenceEnabled)
        XCTAssertFalse(settings.continuityEnabled)

        settings.activityBreakdownEnabled = true
        XCTAssertFalse(settings.sessionEvidenceEnabled,
                       "activity consent must not enable Context evidence")
        XCTAssertFalse(settings.continuityEnabled,
                       "activity consent must not enable Continuity")

        let other = self.settings()
        other.sessionEvidenceEnabled = true
        other.continuityEnabled = true
        XCTAssertFalse(other.activityBreakdownEnabled,
                       "neither existing consent may enable activity scanning")
    }

    func testDisabledCoordinatorNeverScansAnySource() async throws {
        let settings = settings()
        let source = FakeSource(provider: .claude, batch: ActivityEvidenceBatch())
        let subject = coordinator(settings: settings,
                                  history: try HistoryStore(path: ":memory:"),
                                  sources: [source])

        await subject.refresh(snapshots: [snapshot(.claude, used: 10)], now: now)

        let counts = await source.counts()
        XCTAssertEqual(counts.scans, 0, "no transcript may be read while opted out")
        XCTAssertEqual(subject.providerStates[.claude], .disabled)
        XCTAssertNil(subject.breakdown(provider: .claude, label: "5h"))
        XCTAssertNil(subject.lastScanSucceeded)
    }

    // MARK: - Enabled path

    func testEnablingScansImmediatelyAndPublishesReconciledBreakdown() async throws {
        let settings = settings()
        let history = try HistoryStore(path: ":memory:")
        try await history.append(samples: [
            ActivitySample(timestamp: now.addingTimeInterval(-600), provider: .claude,
                           label: "5h", usedPercent: 2,
                           resetsAt: now.addingTimeInterval(3_600)),
            ActivitySample(timestamp: now, provider: .claude, label: "5h",
                           usedPercent: 10, resetsAt: now.addingTimeInterval(3_600)),
        ])
        var batch = ActivityEvidenceBatch()
        batch.segments = [segment(.claude, category: .buildEdit, start: -580, end: -10)]
        let source = FakeSource(provider: .claude, batch: batch)
        let subject = coordinator(settings: settings, history: history, sources: [source])

        await subject.setEnabled(true, snapshots: [snapshot(.claude, used: 10)], now: now)

        let counts = await source.counts()
        XCTAssertEqual(counts.scans, 1)
        XCTAssertEqual(subject.providerStates[.claude], .ready)
        XCTAssertEqual(subject.lastScanSucceeded, true)

        let breakdown = try XCTUnwrap(subject.breakdown(provider: .claude, label: "5h"))
        XCTAssertEqual(breakdown.totalPercent, 10, accuracy: 0.0001)
        XCTAssertEqual(breakdown.rows.reduce(0) { $0 + $1.percent }, 10, accuracy: 0.0001)
        // 2.0 unobserved baseline stays Unclassified; the observed 8.0 delta is built.
        XCTAssertEqual(try percent(breakdown, .buildEdit), 8, accuracy: 0.0001)
        XCTAssertEqual(try percent(breakdown, .unclassified), 2, accuracy: 0.0001)
    }

    func testProviderWithoutASourceStaysUnsupportedAndFullyUnclassified() async throws {
        let settings = settings()
        settings.activityBreakdownEnabled = true
        let history = try HistoryStore(path: ":memory:")
        try await history.append(samples: [
            ActivitySample(timestamp: now, provider: .grok, label: "5h",
                           usedPercent: 7, resetsAt: now.addingTimeInterval(3_600)),
        ])
        let subject = coordinator(settings: settings, history: history, sources: [])

        await subject.refresh(snapshots: [snapshot(.grok, used: 7)], now: now)

        XCTAssertEqual(subject.providerStates[.grok], .unsupported)
        let breakdown = try XCTUnwrap(subject.breakdown(provider: .grok, label: "5h"))
        XCTAssertEqual(try percent(breakdown, .unclassified), 7, accuracy: 0.0001)
        XCTAssertEqual(breakdown.rows.filter { $0.category != .unclassified }
            .reduce(0) { $0 + $1.percent }, 0, accuracy: 0.0001)
    }

    // MARK: - Failure isolation

    func testUnsuccessfulSourceFailsOnlyItsOwnProvider() async throws {
        let settings = settings()
        settings.activityBreakdownEnabled = true
        let history = try HistoryStore(path: ":memory:")
        try await history.append(samples: [
            ActivitySample(timestamp: now, provider: .claude, label: "5h",
                           usedPercent: 4, resetsAt: now.addingTimeInterval(3_600)),
            ActivitySample(timestamp: now, provider: .codex, label: "5h",
                           usedPercent: 6, resetsAt: now.addingTimeInterval(3_600)),
        ])
        var failing = ActivityEvidenceBatch()
        failing.succeeded = false
        let subject = coordinator(
            settings: settings, history: history,
            sources: [FakeSource(provider: .claude, batch: failing),
                      FakeSource(provider: .codex, batch: ActivityEvidenceBatch())])

        await subject.refresh(snapshots: [snapshot(.claude, used: 4),
                                          snapshot(.codex, used: 6)], now: now)

        XCTAssertEqual(subject.providerStates[.claude], .failed)
        XCTAssertEqual(subject.providerStates[.codex], .ready)
        XCTAssertEqual(subject.lastScanSucceeded, false)
        XCTAssertNotNil(subject.breakdown(provider: .codex, label: "5h"),
                        "one failing source must not hide a healthy provider")
    }

    // MARK: - Deletion

    func testDisablingResetsEverySourceAndDeletesStoredAttribution() async throws {
        let settings = settings()
        let history = try HistoryStore(path: ":memory:")
        try await history.append(samples: [
            ActivitySample(timestamp: now.addingTimeInterval(-600), provider: .claude,
                           label: "5h", usedPercent: 2,
                           resetsAt: now.addingTimeInterval(3_600)),
            ActivitySample(timestamp: now, provider: .claude, label: "5h",
                           usedPercent: 10, resetsAt: now.addingTimeInterval(3_600)),
        ])
        var batch = ActivityEvidenceBatch()
        batch.segments = [segment(.claude, category: .buildEdit, start: -580, end: -10)]
        let source = FakeSource(provider: .claude, batch: batch)
        let subject = coordinator(settings: settings, history: history, sources: [source])
        let snapshots = [snapshot(.claude, used: 10)]

        await subject.setEnabled(true, snapshots: snapshots, now: now)
        let stored = try await history.activityAttribution(
            provider: .claude, label: "5h", resetsAt: now.addingTimeInterval(3_600))
        XCTAssertFalse(stored.isEmpty)

        await subject.setEnabled(false, snapshots: snapshots, now: now)

        let counts = await source.counts()
        XCTAssertEqual(counts.resets, 1, "opting out must clear scanner state")
        XCTAssertFalse(settings.activityBreakdownEnabled)
        XCTAssertEqual(subject.providerStates[.claude], .disabled)
        XCTAssertNil(subject.breakdown(provider: .claude, label: "5h"))
        let remaining = try await history.activityAttribution(
            provider: .claude, label: "5h", resetsAt: now.addingTimeInterval(3_600))
        XCTAssertTrue(remaining.isEmpty, "aggregate attribution must be deleted")
        let rawHistory = try await history.samples(provider: .claude)
        XCTAssertFalse(rawHistory.isEmpty,
                       "raw usage history must survive an activity opt-out")
    }

    /// The synthetic UI fixture must produce the approved mockup through the
    /// real allocation path — 4.2 / 2.3 / 1.5 / 0.9 / 0.6 / 0.5 of 10.0% — so
    /// the screenshot state and the shipped engine cannot drift apart.
    func testTheUIFixtureProducesTheApprovedMockupThroughTheRealPipeline() async throws {
        let settings = settings()
        settings.activityBreakdownEnabled = true
        let history = try HistoryStore(path: ":memory:")
        let fixture = UIFixture.activityBreakdown
        await fixture.seedHistory(history)
        let subject = ActivityAttributionCoordinator(
            sources: fixture.activitySources, history: history, settings: settings,
            home: FileManager.default.temporaryDirectory)
        let claude = try XCTUnwrap(fixture.providers.first { $0.id == .claude })
        let snapshot = try await claude.fetchUsage(now: UIFixture.fixtureNow)

        await subject.refresh(snapshots: [snapshot], now: UIFixture.fixtureNow)

        let breakdown = try XCTUnwrap(subject.breakdown(provider: .claude, label: "5h"))
        XCTAssertEqual(breakdown.rows.map(\.percent),
                       [4.2, 2.3, 1.5, 0.9, 0.6, 0.5])
        XCTAssertEqual(breakdown.rows.reduce(0) { $0 + $1.percent }, 10,
                       accuracy: 0.0001)
        XCTAssertEqual(breakdown.totalPercent, 10, accuracy: 0.0001)
        XCTAssertEqual(subject.providerStates[.claude], .ready)

        // The weekly window has no seeded evidence, so it is honestly all
        // Unclassified rather than borrowing the five-hour attribution.
        let weekly = try XCTUnwrap(subject.breakdown(provider: .claude, label: "week"))
        XCTAssertEqual(try percent(weekly, .unclassified), 40, accuracy: 0.0001)
    }

    func testRescanningIsIdempotentAcrossRepeatedRefreshes() async throws {
        let settings = settings()
        settings.activityBreakdownEnabled = true
        let history = try HistoryStore(path: ":memory:")
        try await history.append(samples: [
            ActivitySample(timestamp: now.addingTimeInterval(-600), provider: .claude,
                           label: "5h", usedPercent: 2,
                           resetsAt: now.addingTimeInterval(3_600)),
            ActivitySample(timestamp: now, provider: .claude, label: "5h",
                           usedPercent: 10, resetsAt: now.addingTimeInterval(3_600)),
        ])
        var batch = ActivityEvidenceBatch()
        batch.segments = [segment(.claude, category: .buildEdit, start: -580, end: -10)]
        let subject = coordinator(
            settings: settings, history: history,
            sources: [FakeSource(provider: .claude, batch: batch)])
        let snapshots = [snapshot(.claude, used: 10)]

        await subject.refresh(snapshots: snapshots, now: now)
        let first = subject.breakdown(provider: .claude, label: "5h")
        await subject.refresh(snapshots: snapshots, now: now)
        let second = subject.breakdown(provider: .claude, label: "5h")

        XCTAssertEqual(first, second, "a repeated scan must not double-count")
    }
}
