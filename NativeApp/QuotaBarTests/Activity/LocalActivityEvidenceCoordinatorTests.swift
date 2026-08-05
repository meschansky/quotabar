import XCTest
@testable import QuotaBar

/// Records the order sources were scanned in, so batch construction can be
/// proven stable rather than dependent on dictionary ordering.
actor ScanOrderLog {
    private(set) var providers: [ProviderID] = []

    func record(_ provider: ProviderID) { providers.append(provider) }
}

/// Counts scans and resets without touching the filesystem, so "off means
/// nothing was read" stays provable now that the hub — not the attribution
/// coordinator — owns the sources.
///
/// Deliberately not private: `ContextWiringTests` uses the same double to prove
/// the app-level wiring performs exactly one scan per refresh.
actor CountingEvidenceSource: ActivityEvidenceSource {
    nonisolated let provider: ProviderID
    private let batch: ActivityEvidenceBatch
    private let log: ScanOrderLog?
    private(set) var scanCount = 0
    private(set) var resetCount = 0
    private(set) var lastSince: Date?

    init(provider: ProviderID,
         batch: ActivityEvidenceBatch = ActivityEvidenceBatch(),
         log: ScanOrderLog? = nil) {
        self.provider = provider
        self.batch = batch
        self.log = log
    }

    func scan(home: URL, since: Date) async -> ActivityEvidenceBatch {
        scanCount += 1
        lastSince = since
        await log?.record(provider)
        return batch
    }

    func reset() async { resetCount += 1 }
}

/// One scan per refresh, shared by every consumer.
///
/// The sources are incremental readers: whoever scans first consumes the
/// records and advances the cursor. If Activity Breakdown and Spike Guard each
/// scanned for themselves, the second would silently see nothing. These tests
/// pin the single-scan guarantee, and the opt-out guarantee that moved here
/// with the sources.
final class LocalActivityEvidenceCoordinatorTests: XCTestCase {

    private let now = ISO8601.date(from: "2026-08-05T12:00:00Z")!
    private let home = FileManager.default.temporaryDirectory

    private func segment(_ provider: ProviderID) -> ActivitySegmentEvidence {
        ActivitySegmentEvidence(provider: provider,
                                startedAt: now.addingTimeInterval(-600),
                                endedAt: now.addingTimeInterval(-60),
                                category: .buildEdit, confidence: .medium,
                                usageWeight: nil)
    }

    // MARK: - One scan per refresh

    /// The single-scan guarantee itself. Whether the batch then reaches two
    /// consumers is `ContextWiringTests`' job, and Task 6's to make real.
    func testEachSourceIsScannedExactlyOncePerRefresh() async {
        let claude = CountingEvidenceSource(provider: .claude)
        let codex = CountingEvidenceSource(provider: .codex)
        let hub = LocalActivityEvidenceCoordinator(sources: [claude, codex],
                                                   home: home)

        _ = await hub.refresh(enabled: true, now: now)

        let claudeScans = await claude.scanCount
        let codexScans = await codex.scanCount
        XCTAssertEqual(claudeScans, 1)
        XCTAssertEqual(codexScans, 1)
    }

    /// The batch is handed over whole. Nothing here may strip, copy, or persist
    /// the transient session evidence Spike Guard reads.
    func testBatchesArePassedThroughUntouched() async {
        var batch = ActivityEvidenceBatch()
        batch.segments = [segment(.claude)]
        batch.sessions = [ActivitySessionEvidence(
            provider: .claude, sessionKey: 7, projectName: "demo",
            lastActivityAt: now, category: .buildEdit, confidence: .medium)]
        let hub = LocalActivityEvidenceCoordinator(
            sources: [CountingEvidenceSource(provider: .claude, batch: batch)],
            home: home)

        let batches = await hub.refresh(enabled: true, now: now)

        XCTAssertEqual(batches[.claude], batch)
    }

    /// Every source is asked for the same bounded window, so a shared scan can
    /// never read further back than retention on any consumer's behalf.
    ///
    /// The expected instant is written out independently — fourteen days of
    /// seconds — rather than reusing the production expression, which would
    /// agree with itself however wrong it was.
    func testEverySourceIsScannedOverTheSameRetentionWindow() async {
        let claude = CountingEvidenceSource(provider: .claude)
        let codex = CountingEvidenceSource(provider: .codex)
        let hub = LocalActivityEvidenceCoordinator(sources: [claude, codex],
                                                   home: home)

        _ = await hub.refresh(enabled: true, now: now)

        // 2026-08-05T12:00:00Z minus fourteen days.
        let expected = ISO8601.date(from: "2026-07-22T12:00:00Z")!
        let claudeSince = await claude.lastSince
        let codexSince = await codex.lastSince
        XCTAssertEqual(claudeSince, expected)
        XCTAssertEqual(codexSince, expected)
    }

    // MARK: - Consent

    /// The opt-out guarantee that used to live on the attribution coordinator:
    /// while disabled, no transcript is read at all.
    func testDisabledHubNeverScansAndNeverResetsWhatItNeverStarted() async {
        let source = CountingEvidenceSource(provider: .claude)
        let hub = LocalActivityEvidenceCoordinator(sources: [source], home: home)

        let batches = await hub.refresh(enabled: false, now: now)
        XCTAssertTrue(batches.isEmpty)

        let scans = await source.scanCount
        let resets = await source.resetCount
        XCTAssertEqual(scans, 0, "no transcript may be read while opted out")
        XCTAssertEqual(resets, 0,
                       "a hub that never scanned has no scanner state to clear")
    }

    func testDisabledHubResetsOnceAndReturnsNoBatches() async {
        let source = CountingEvidenceSource(provider: .claude)
        let hub = LocalActivityEvidenceCoordinator(sources: [source], home: home)
        _ = await hub.refresh(enabled: true, now: now)
        let first = await hub.refresh(enabled: false, now: now)
        XCTAssertTrue(first.isEmpty)
        let second = await hub.refresh(enabled: false, now: now)
        XCTAssertTrue(second.isEmpty)
        let resets = await source.resetCount
        XCTAssertEqual(resets, 1)
    }

    /// The delete action clears scanner state without changing consent. It also
    /// clears the latch, so an opt-out arriving straight afterwards does not
    /// reset scanners that were reset moments ago.
    func testResetClearsEverySourceWithoutRearmingARedundantOptOutReset() async {
        let claude = CountingEvidenceSource(provider: .claude)
        let codex = CountingEvidenceSource(provider: .codex)
        let hub = LocalActivityEvidenceCoordinator(sources: [claude, codex],
                                                   home: home)
        _ = await hub.refresh(enabled: true, now: now)

        await hub.reset()
        let claudeAfterDelete = await claude.resetCount
        let codexAfterDelete = await codex.resetCount
        XCTAssertEqual(claudeAfterDelete, 1)
        XCTAssertEqual(codexAfterDelete, 1)

        _ = await hub.refresh(enabled: false, now: now)

        let claudeAfterOptOut = await claude.resetCount
        let codexAfterOptOut = await codex.resetCount
        XCTAssertEqual(claudeAfterOptOut, 1, "nothing has been scanned since the reset")
        XCTAssertEqual(codexAfterOptOut, 1)
    }

    // MARK: - Isolation and ordering

    func testOneFailingSourceStillProducesTheOtherProvidersBatch() async {
        var failing = ActivityEvidenceBatch()
        failing.succeeded = false
        var healthy = ActivityEvidenceBatch()
        healthy.segments = [segment(.codex)]
        let hub = LocalActivityEvidenceCoordinator(
            sources: [CountingEvidenceSource(provider: .claude, batch: failing),
                      CountingEvidenceSource(provider: .codex, batch: healthy)],
            home: home)

        let batches = await hub.refresh(enabled: true, now: now)

        XCTAssertEqual(batches[.claude]?.succeeded, false)
        XCTAssertEqual(batches[.codex]?.segments, healthy.segments,
                       "one failing source must not suppress a healthy one")
    }

    func testSourcesAreScannedInTheOrderTheyWereConfigured() async {
        let log = ScanOrderLog()
        let hub = LocalActivityEvidenceCoordinator(
            sources: [CountingEvidenceSource(provider: .claude, log: log),
                      CountingEvidenceSource(provider: .codex, log: log)],
            home: home)

        let batches = await hub.refresh(enabled: true, now: now)

        let order = await log.providers
        XCTAssertEqual(order, [.claude, .codex],
                       "scan order must not depend on dictionary ordering")
        XCTAssertEqual(Set(batches.keys), Set([ProviderID.claude, .codex]))
    }
}
