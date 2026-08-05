import XCTest
@testable import QuotaBar

/// The opt-in gate, the deletion path, and the isolation guarantee: activity
/// attribution is off until asked for, deleting removes every aggregate, and a
/// failed batch never takes usage refresh or another provider down with it.
///
/// This coordinator no longer owns evidence sources — `LocalActivityEvidenceCoordinator`
/// scans once per refresh and hands the batches to every consumer — so the
/// "opted out means nothing is read" proof lives in
/// `LocalActivityEvidenceCoordinatorTests` and `ContextWiringTests`. What is
/// proven here is that a supplied batch is allocated correctly and that an
/// absent one is presented honestly.
@MainActor
final class ActivityAttributionCoordinatorTests: XCTestCase {

    private let now = ISO8601.date(from: "2026-08-05T12:00:00Z")!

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

    private func coordinator(settings: SettingsStore, history: HistoryStore)
        -> ActivityAttributionCoordinator {
        ActivityAttributionCoordinator(history: history, settings: settings)
    }

    /// A batch carrying the given segments, as the shared hub would hand it over.
    private func batch(_ segments: [ActivitySegmentEvidence] = [],
                       succeeded: Bool = true) -> ActivityEvidenceBatch {
        var value = ActivityEvidenceBatch()
        value.segments = segments
        value.succeeded = succeeded
        return value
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

    /// The gate still holds on this side of the hand-off: even if a batch
    /// arrives while the user is opted out, none of it is allocated, stored, or
    /// published.
    func testDisabledCoordinatorIgnoresEveryBatchItIsHanded() async throws {
        let settings = settings()
        let subject = coordinator(settings: settings,
                                  history: try HistoryStore(path: ":memory:"))

        await subject.refresh(
            snapshots: [snapshot(.claude, used: 10)], now: now,
            batches: [.claude: batch([segment(.claude, category: .buildEdit,
                                              start: -580, end: -10)])])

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
        let subject = coordinator(settings: settings, history: history)
        let batches = [ProviderID.claude: batch(
            [segment(.claude, category: .buildEdit, start: -580, end: -10)])]

        await subject.setEnabled(true, snapshots: [snapshot(.claude, used: 10)],
                                 now: now, batches: batches)

        XCTAssertEqual(subject.providerStates[.claude], .ready)
        XCTAssertEqual(subject.lastScanSucceeded, true)

        let breakdown = try XCTUnwrap(subject.breakdown(provider: .claude, label: "5h"))
        XCTAssertEqual(breakdown.totalPercent, 10, accuracy: 0.0001)
        XCTAssertEqual(breakdown.rows.reduce(0) { $0 + $1.percent }, 10, accuracy: 0.0001)
        // 2.0 unobserved baseline stays Unclassified; the observed 8.0 delta is built.
        XCTAssertEqual(try percent(breakdown, .buildEdit), 8, accuracy: 0.0001)
        XCTAssertEqual(try percent(breakdown, .unclassified), 2, accuracy: 0.0001)
    }

    /// No batch for a provider means no source produced one — the provider is
    /// unsupported, and saying so is not the same as saying it did nothing.
    func testProviderWithoutABatchStaysUnsupportedAndFullyUnclassified() async throws {
        let settings = settings()
        settings.activityBreakdownEnabled = true
        let history = try HistoryStore(path: ":memory:")
        try await history.append(samples: [
            ActivitySample(timestamp: now, provider: .grok, label: "5h",
                           usedPercent: 7, resetsAt: now.addingTimeInterval(3_600)),
        ])
        let subject = coordinator(settings: settings, history: history)

        await subject.refresh(snapshots: [snapshot(.grok, used: 7)], now: now,
                              batches: [:])

        XCTAssertEqual(subject.providerStates[.grok], .unsupported)
        let breakdown = try XCTUnwrap(subject.breakdown(provider: .grok, label: "5h"))
        XCTAssertEqual(try percent(breakdown, .unclassified), 7, accuracy: 0.0001)
        XCTAssertEqual(breakdown.rows.filter { $0.category != .unclassified }
            .reduce(0) { $0 + $1.percent }, 0, accuracy: 0.0001)
    }

    // MARK: - Failure isolation

    func testUnsuccessfulBatchFailsOnlyItsOwnProvider() async throws {
        let settings = settings()
        settings.activityBreakdownEnabled = true
        let history = try HistoryStore(path: ":memory:")
        try await history.append(samples: [
            ActivitySample(timestamp: now, provider: .claude, label: "5h",
                           usedPercent: 4, resetsAt: now.addingTimeInterval(3_600)),
            ActivitySample(timestamp: now, provider: .codex, label: "5h",
                           usedPercent: 6, resetsAt: now.addingTimeInterval(3_600)),
        ])
        let subject = coordinator(settings: settings, history: history)

        await subject.refresh(snapshots: [snapshot(.claude, used: 4),
                                          snapshot(.codex, used: 6)], now: now,
                              batches: [.claude: batch(succeeded: false),
                                        .codex: batch()])

        XCTAssertEqual(subject.providerStates[.claude], .failed)
        XCTAssertEqual(subject.providerStates[.codex], .ready)
        XCTAssertEqual(subject.lastScanSucceeded, false)
        XCTAssertNotNil(subject.breakdown(provider: .codex, label: "5h"),
                        "one failed batch must not hide a healthy provider")
    }

    // MARK: - Deletion

    /// Opting out deletes every aggregate and leaves raw usage history alone.
    /// The other half of the old guarantee — that opting out also clears
    /// scanner state so nothing is read again — is now the shared hub's, and is
    /// proven by `LocalActivityEvidenceCoordinatorTests`.
    func testDisablingDeletesStoredAttributionAndKeepsRawHistory() async throws {
        let settings = settings()
        let history = try HistoryStore(path: ":memory:")
        try await history.append(samples: [
            ActivitySample(timestamp: now.addingTimeInterval(-600), provider: .claude,
                           label: "5h", usedPercent: 2,
                           resetsAt: now.addingTimeInterval(3_600)),
            ActivitySample(timestamp: now, provider: .claude, label: "5h",
                           usedPercent: 10, resetsAt: now.addingTimeInterval(3_600)),
        ])
        let subject = coordinator(settings: settings, history: history)
        let snapshots = [snapshot(.claude, used: 10)]
        let batches = [ProviderID.claude: batch(
            [segment(.claude, category: .buildEdit, start: -580, end: -10)])]

        await subject.setEnabled(true, snapshots: snapshots, now: now,
                                 batches: batches)
        let stored = try await history.activityAttribution(
            provider: .claude, label: "5h", resetsAt: now.addingTimeInterval(3_600))
        XCTAssertFalse(stored.isEmpty)

        await subject.setEnabled(false, snapshots: snapshots, now: now, batches: [:])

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
        let subject = ActivityAttributionCoordinator(history: history,
                                                     settings: settings)
        let hub = LocalActivityEvidenceCoordinator(
            sources: fixture.activitySources,
            home: FileManager.default.temporaryDirectory)
        let claude = try XCTUnwrap(fixture.providers.first { $0.id == .claude })
        let snapshot = try await claude.fetchUsage(now: UIFixture.fixtureNow)

        let batches = await hub.refresh(enabled: true, now: UIFixture.fixtureNow)
        await subject.refresh(snapshots: [snapshot], now: UIFixture.fixtureNow,
                              batches: batches)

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
        let subject = coordinator(settings: settings, history: history)
        let snapshots = [snapshot(.claude, used: 10)]
        let batches = [ProviderID.claude: batch(
            [segment(.claude, category: .buildEdit, start: -580, end: -10)])]

        await subject.refresh(snapshots: snapshots, now: now, batches: batches)
        let first = subject.breakdown(provider: .claude, label: "5h")
        await subject.refresh(snapshots: snapshots, now: now, batches: batches)
        let second = subject.breakdown(provider: .claude, label: "5h")

        XCTAssertEqual(first, second, "a repeated scan must not double-count")
    }
}
