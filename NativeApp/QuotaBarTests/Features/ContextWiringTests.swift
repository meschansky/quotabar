import XCTest
@testable import QuotaBar

/// A provider whose one window the test dictates, so a wiring test can have
/// real snapshots without a network or Keychain call.
private struct WiringUsageProvider: UsageProvider {
    let id: ProviderID = .claude
    let percent: Double
    let resetsAt: Date

    func detect() async -> ConnectionState { .connected }

    func fetchUsage(now: Date) async throws -> UsageSnapshot {
        UsageSnapshot(provider: id,
                      windows: [UsageWindow(label: "5h", usedPercent: percent,
                                            resetsAt: resetsAt, approximate: false)],
                      status: .ok, fetchedAt: now)
    }
}

/// Proves the evidence scanner is wired into `AppEnvironment` and, critically,
/// that the opt-in gate actually holds: with `sessionEvidenceEnabled` off, no
/// transcript file is ever opened.
@MainActor
final class ContextWiringTests: XCTestCase {

    private func store() -> SettingsStore {
        let suite = UserDefaults(suiteName: "quotabar.context.\(UUID().uuidString)")!
        return SettingsStore(defaults: suite)
    }

    /// A fixture home with both the usual context files (skills, CLAUDE.md,
    /// MCP config) *and* a Claude Code transcript under `.claude/projects`,
    /// so the same home exercises both the ledger scan and the evidence scan.
    private func homeWithTranscript() throws -> URL {
        let home = try ContextHomeFixture.make()
        let session = home.appendingPathComponent(".claude/projects/-Users-someone-demo")
        try FileManager.default.createDirectory(
            at: session, withIntermediateDirectories: true)
        let line = #"{"type":"assistant","timestamp":"2026-08-01T09:00:00.000Z","message":{"usage":{"cache_creation_input_tokens":10,"cache_read_input_tokens":20},"content":[{"type":"tool_use","name":"Bash"}]}}"# + "\n"
        try line.write(to: session.appendingPathComponent("a.jsonl"),
                       atomically: true, encoding: .utf8)
        return home
    }

    private func environment(settings: SettingsStore, home: URL,
                             activitySources: [any ActivityEvidenceSource]? = nil)
        throws -> AppEnvironment {
        AppEnvironment(settings: settings,
                      history: try HistoryStore(path: ":memory:"),
                      providers: [],
                      homeDirectory: home,
                      activitySources: activitySources)
    }

    /// History with a four-day personal baseline of ordinary late-phase burn
    /// plus a live burn six times that pace, so Spike Guard has something real
    /// to say and Activity Breakdown has deltas to allocate.
    private func seededHistory(now: Date, reset: Date) async throws -> HistoryStore {
        let store = try HistoryStore(path: ":memory:")
        var samples: [ActivitySample] = []
        for day in 1...4 {
            let anchor = now.addingTimeInterval(-Double(day) * 86_400)
            let dayReset = anchor.addingTimeInterval(3_000)
            for step in 0...2 {
                samples.append(ActivitySample(
                    timestamp: anchor.addingTimeInterval(Double(step) * 600),
                    provider: .claude, label: "5h",
                    usedPercent: 20 + Double(step) * 2, resetsAt: dayReset))
            }
        }
        for (offset, used) in [(-600.0, 50.0), (-300.0, 56.0), (-60.0, 62.0)] {
            samples.append(ActivitySample(timestamp: now.addingTimeInterval(offset),
                                          provider: .claude, label: "5h",
                                          usedPercent: used, resetsAt: reset))
        }
        try await store.append(samples: samples)
        return store
    }

    /// One evidence batch carrying both what Activity Breakdown reads
    /// (segments) and what Spike Guard reads (transient sessions).
    private func sharedBatch(now: Date) -> ActivityEvidenceBatch {
        var batch = ActivityEvidenceBatch()
        batch.segments = [ActivitySegmentEvidence(
            provider: .claude, startedAt: now.addingTimeInterval(-600),
            endedAt: now.addingTimeInterval(-30), category: .buildEdit,
            confidence: .medium, usageWeight: nil)]
        batch.sessions = [
            ActivitySessionEvidence(provider: .claude, sessionKey: 1,
                                    projectName: "alpha", lastActivityAt: now,
                                    category: .buildEdit, confidence: .medium),
            ActivitySessionEvidence(provider: .claude, sessionKey: 2,
                                    projectName: "bravo", lastActivityAt: now,
                                    category: .debugTest, confidence: .medium),
        ]
        return batch
    }

    /// An environment with both local-insight features on, real snapshots, and
    /// seeded history — the only shape in which both consumers can be observed
    /// producing something from a single shared scan.
    private func bothFeaturesEnvironment(
        home: URL, source: CountingEvidenceSource, now: Date, reset: Date
    ) async throws -> (AppEnvironment, SettingsStore) {
        let settings = store()
        settings.activityBreakdownEnabled = true
        settings.spikeGuardEnabled = true
        settings.replaceProviderSelection(enabled: [.claude], primary: .claude)
        let environment = AppEnvironment(
            settings: settings,
            history: try await seededHistory(now: now, reset: reset),
            providers: [WiringUsageProvider(percent: 62, resetsAt: reset)],
            homeDirectory: home,
            activitySources: [source])
        return (environment, settings)
    }

    func testEvidenceIsOffByDefault() {
        XCTAssertFalse(store().sessionEvidenceEnabled)
    }

    /// Opening the Context page before the first scan lands must say it is
    /// still reading. The seed presentation is an empty ledger, which reads as
    /// a finished answer of "you have nothing" unless it is marked.
    func testContextIsMarkedScanningUntilTheFirstRefreshLands() async throws {
        let home = try ContextHomeFixture.make()
        defer { ContextHomeFixture.remove(home) }
        let environment = try environment(settings: store(), home: home)

        XCTAssertTrue(environment.context.isScanning)
        XCTAssertEqual(environment.context.alwaysTokensText, "—")

        await environment.refreshContext()

        XCTAssertFalse(environment.context.isScanning)
        XCTAssertNotEqual(environment.context.alwaysTokensText, "—")
    }

    func testEvidenceTogglePersists() {
        let settings = store()
        settings.sessionEvidenceEnabled = true
        XCTAssertTrue(settings.sessionEvidenceEnabled)
    }

    /// The real proof of the gate: with the flag off, `refreshContext()` must
    /// never open the transcript file at all — not merely return an empty
    /// result. `SessionEvidence` remembers, per file, whether it has ever
    /// been opened (its offset table), so a *second*, direct scan against the
    /// very same `evidence` actor instance tells us the truth: if
    /// `refreshContext()` had opened the file, this direct call would see it
    /// already accounted for and report `filesOpened == 0`. Seeing
    /// `filesOpened > 0` here means this is the file's first time being
    /// opened by that actor — i.e. `refreshContext()` never touched it.
    func testEvidenceOffGateNeverOpensTranscriptFiles() async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let settings = store()
        XCTAssertFalse(settings.sessionEvidenceEnabled)
        let environment = try environment(settings: settings, home: home)

        await environment.refreshContext()

        let followUp = await environment.evidence.scan(
            projectsRoot: home.appendingPathComponent(".claude/projects"), since: nil)
        XCTAssertGreaterThan(followUp.filesOpened, 0,
            "the transcript must still be unopened after refreshContext() ran with the flag off")
        XCTAssertFalse(environment.context.rows.isEmpty,
            "the ledger side must still have run and produced rows")
    }

    /// The other half of the proof: with the flag on, the scanner does run.
    /// Here the same direct follow-up scan must report `filesOpened == 0`,
    /// because `refreshContext()` already opened and consumed the file.
    func testEvidenceOnGateActuallyRunsTheScanner() async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let settings = store()
        settings.sessionEvidenceEnabled = true
        let environment = try environment(settings: settings, home: home)

        await environment.refreshContext()

        let followUp = await environment.evidence.scan(
            projectsRoot: home.appendingPathComponent(".claude/projects"), since: nil)
        XCTAssertEqual(followUp.filesOpened, 0,
            "refreshContext() must already have opened and consumed the transcript")
        XCTAssertFalse(environment.context.rows.isEmpty,
            "the ledger side must still have run and produced rows")
    }

    /// Flipping the toggle must not require an app restart to take effect.
    /// `setSessionEvidenceEnabled` is the one place that happens, so this
    /// exercises it directly rather than through SwiftUI's `onChange`, which
    /// isn't reachable from a headless test. Before any refresh has run,
    /// `context` is still the default empty ledger, so seeing every
    /// configured MCP server turn up as unused is proof the toggle's `true`
    /// path actually re-scanned rather than a no-op.
    func testTogglingEvidenceOnTriggersARefresh() async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let settings = store()
        let environment = try environment(settings: settings, home: home)
        XCTAssertTrue(environment.context.unusedServers.isEmpty,
            "nothing has been scanned yet")

        await environment.setSessionEvidenceEnabled(true)

        XCTAssertTrue(settings.sessionEvidenceEnabled)
        XCTAssertFalse(environment.context.unusedServers.isEmpty,
            "the fixture's MCP servers were never called in the transcript, so " +
            "turning evidence on must flag them unused right away")
    }

    /// The other direction: turning the toggle back off must clear the
    /// evidence-derived unused-server verdicts immediately too, not just stop
    /// updating them.
    /// Continuity Mode has a separate opt-in from Context Ledger evidence.
    /// Turning Continuity off must leave Context evidence alone, and Continuity
    /// must stay disabled by default even when evidence is on.
    func testContinuityConsentIsIndependentOfSessionEvidence() async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let settings = store()
        XCTAssertFalse(settings.continuityEnabled)
        XCTAssertFalse(settings.sessionEvidenceEnabled)

        let environment = try environment(settings: settings, home: home)
        await environment.setSessionEvidenceEnabled(true)
        XCTAssertTrue(settings.sessionEvidenceEnabled)
        XCTAssertFalse(settings.continuityEnabled)
        XCTAssertEqual(environment.continuity.state, .disabled)

        await environment.setContinuityEnabled(true)
        XCTAssertTrue(settings.continuityEnabled)
        // Continuity may be noRecentSession or ready depending on fixtures,
        // but must not remain disabled after an explicit enable.
        XCTAssertNotEqual(environment.continuity.state, .disabled)

        await environment.setContinuityEnabled(false)
        XCTAssertFalse(settings.continuityEnabled)
        XCTAssertEqual(environment.continuity.state, .disabled)
        // Context evidence remains independently enabled.
        XCTAssertTrue(settings.sessionEvidenceEnabled)
    }

    /// Activity Breakdown is a third, independent consent. Turning it on must
    /// not start Context evidence or Continuity scanning, and turning either of
    /// those on must not start transcript classification.
    func testActivityBreakdownConsentIsIndependentOfContextAndContinuity() async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let settings = store()
        let environment = try environment(settings: settings, home: home)
        XCTAssertFalse(settings.activityBreakdownEnabled)

        await environment.setActivityBreakdownEnabled(true)

        XCTAssertTrue(settings.activityBreakdownEnabled)
        XCTAssertFalse(settings.sessionEvidenceEnabled)
        XCTAssertFalse(settings.continuityEnabled)

        await environment.setSessionEvidenceEnabled(true)
        await environment.setContinuityEnabled(true)
        await environment.setActivityBreakdownEnabled(false)

        XCTAssertFalse(settings.activityBreakdownEnabled)
        XCTAssertTrue(settings.sessionEvidenceEnabled,
                      "an activity opt-out must not revoke Context consent")
        XCTAssertTrue(settings.continuityEnabled,
                      "an activity opt-out must not revoke Continuity consent")
    }

    /// The gate is proven by behaviour, not by the flag: with activity off no
    /// source is scanned at all, the coordinator publishes `.disabled`, and no
    /// breakdown exists to read.
    func testActivityScanningDoesNotRunWhileOptedOut() async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let source = CountingEvidenceSource(provider: .claude)
        let environment = try environment(settings: store(), home: home,
                                          activitySources: [source])
        await environment.refreshLocalInsights()

        let scans = await source.scanCount
        XCTAssertEqual(scans, 0, "no transcript may be read while opted out")
        XCTAssertTrue(environment.activity.breakdowns.isEmpty)
        XCTAssertNil(environment.activity.lastScanSucceeded)
        XCTAssertFalse(environment.activity.providerStates.values.contains {
            $0 != .disabled
        })
    }

    /// The sources are incremental readers: whoever scans first consumes the
    /// records and advances the cursor. So one refresh must scan each source
    /// exactly once and hand the same batch to both consumers — otherwise
    /// whichever ran second would silently see nothing.
    ///
    /// Both halves are asserted from real published output: Activity Breakdown
    /// must show the batch's segments allocated, and Spike Guard must count the
    /// batch's sessions. Either being empty is the bug this test exists for.
    func testOneEvidenceScanPerRefreshFeedsEveryConsumer() async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let now = Date()
        let reset = now.addingTimeInterval(3_600)
        let source = CountingEvidenceSource(provider: .claude,
                                            batch: sharedBatch(now: now))
        let (environment, _) = try await bothFeaturesEnvironment(
            home: home, source: source, now: now, reset: reset)

        await environment.coordinator.refresh()

        let scans = await source.scanCount
        XCTAssertEqual(scans, 1, "one refresh must scan each source exactly once")

        let breakdown = try XCTUnwrap(
            environment.activity.breakdown(provider: .claude, label: "5h"))
        let built = try XCTUnwrap(breakdown.rows.first { $0.category == .buildEdit })
        XCTAssertGreaterThan(built.percent, 0,
            "Activity Breakdown must have seen the segments from that one scan")

        let assessment = try XCTUnwrap(
            environment.spikeGuard.assessment(provider: .claude, label: "5h"))
        XCTAssertEqual(assessment.sessionCount, 2,
            "Spike Guard must have seen the sessions from the same scan")
        XCTAssertEqual(assessment.projectCount, 2)
        XCTAssertEqual(assessment.phase, .watching,
            "and must have reached a real verdict, not just counted sessions")
    }

    /// The alert path, end to end: a real sustained spike through the real
    /// coordinator produces exactly one alert, worded from aggregates only.
    /// The evidence batch behind it carries project names — none of them may
    /// reach the one surface macOS shows on a lock screen.
    func testASustainedSpikeIsAnnouncedOnceAndNamesNothing() async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let now = Date()
        let reset = now.addingTimeInterval(3_600)
        let source = CountingEvidenceSource(provider: .claude,
                                            batch: sharedBatch(now: now))
        let (environment, settings) = try await bothFeaturesEnvironment(
            home: home, source: source, now: now, reset: reset)
        settings.alertsEnabled = true

        // First evaluation only watches; the spike has to sustain.
        await environment.coordinator.refresh()
        XCTAssertTrue(environment.plannedSpikeAlerts().isEmpty,
                      "a first anomalous reading is not an alert")

        await environment.refreshLocalInsights(now: now.addingTimeInterval(301))

        let alerts = environment.plannedSpikeAlerts()
        XCTAssertEqual(alerts.count, 1)
        let alert = try XCTUnwrap(alerts.first)
        XCTAssertEqual(alert.kind, .spike)
        XCTAssertEqual(alert.title, "Claude usage spike")
        XCTAssertTrue(alert.body.contains("2 local sessions may be contributing"),
                      alert.body)
        XCTAssertTrue(alert.body.contains("x your normal pace"), alert.body)
        for forbidden in ["alpha", "bravo", "Build & edit", "Debug", home.path] {
            XCTAssertFalse(alert.body.contains(forbidden), forbidden)
            XCTAssertFalse(alert.title.contains(forbidden), forbidden)
            XCTAssertFalse(alert.id.contains(forbidden), forbidden)
        }

        // The same event does not announce itself twice.
        await environment.refreshLocalInsights(now: now.addingTimeInterval(360))
        XCTAssertTrue(environment.plannedSpikeAlerts().isEmpty,
                      "one event, one alert")
    }

    /// Turning global alerts off silences the spike alert without touching the
    /// feature: the card still says what is happening, macOS says nothing.
    func testGlobalAlertsOffSilencesTheSpikeWithoutDisablingTheFeature() async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let now = Date()
        let reset = now.addingTimeInterval(3_600)
        let source = CountingEvidenceSource(provider: .claude,
                                            batch: sharedBatch(now: now))
        let (environment, settings) = try await bothFeaturesEnvironment(
            home: home, source: source, now: now, reset: reset)
        settings.alertsEnabled = false

        await environment.coordinator.refresh()
        await environment.refreshLocalInsights(now: now.addingTimeInterval(301))

        XCTAssertTrue(environment.plannedSpikeAlerts().isEmpty)
        XCTAssertEqual(environment.spikeGuard.assessment(provider: .claude,
                                                         label: "5h")?.phase,
                       .active, "the feature itself keeps working")
    }

    /// Each feature's opt-out is its own. Turning Spike Guard off deletes its
    /// events and clears its published state, and leaves Activity Breakdown's
    /// rows exactly where they were.
    func testDisablingSpikeGuardLeavesActivityBreakdownUntouched() async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let now = Date()
        let reset = now.addingTimeInterval(3_600)
        let source = CountingEvidenceSource(provider: .claude,
                                            batch: sharedBatch(now: now))
        let (environment, settings) = try await bothFeaturesEnvironment(
            home: home, source: source, now: now, reset: reset)
        await environment.coordinator.refresh()
        let before = try XCTUnwrap(
            environment.activity.breakdown(provider: .claude, label: "5h"))

        await environment.setSpikeGuardEnabled(false)

        XCTAssertFalse(settings.spikeGuardEnabled)
        XCTAssertTrue(settings.activityBreakdownEnabled,
                      "a Spike Guard opt-out must not revoke activity consent")
        XCTAssertTrue(environment.spikeGuard.assessments.isEmpty)
        XCTAssertTrue(environment.spikeGuard.contributors.isEmpty)
        XCTAssertEqual(environment.activity.breakdown(provider: .claude, label: "5h"),
                       before, "the other feature's rows are none of its business")
    }

    /// The shared scanners' lifecycle, which nothing observed before: deleting
    /// activity history resets them, and dropping that call must fail a test.
    func testDeletingActivityHistoryResetsTheSharedScanners() async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let source = CountingEvidenceSource(provider: .claude)
        let settings = store()
        settings.activityBreakdownEnabled = true
        let environment = try environment(settings: settings, home: home,
                                          activitySources: [source])
        await environment.refreshLocalInsights()

        await environment.deleteActivityHistory()

        let resets = await source.resetCount
        XCTAssertEqual(resets, 1)
    }

    /// One feature opting out must not reset scanners the other still needs —
    /// their cursors are shared, and clearing them would re-read consumed
    /// records on the survivor's behalf.
    func testDisablingOneFeatureKeepsTheSharedScannersAliveForTheOther()
        async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let source = CountingEvidenceSource(provider: .claude)
        let settings = store()
        settings.activityBreakdownEnabled = true
        settings.spikeGuardEnabled = true
        let environment = try environment(settings: settings, home: home,
                                          activitySources: [source])
        await environment.refreshLocalInsights()

        await environment.setActivityBreakdownEnabled(false)

        let resets = await source.resetCount
        XCTAssertEqual(resets, 0, "Spike Guard still needs those scanners")
        let scans = await source.scanCount
        XCTAssertEqual(scans, 2, "the opt-out still performed the shared scan")
    }

    /// Consent is written before the hub's enable expression is computed. With
    /// Spike Guard off, turning Activity Breakdown off must scan nothing at
    /// all — a stale read of the flag would scan for a feature the user just
    /// switched off.
    func testTurningActivityBreakdownOffScansNothingWhenNobodyElseWantsIt()
        async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let source = CountingEvidenceSource(provider: .claude)
        let settings = store()
        settings.activityBreakdownEnabled = true
        let environment = try environment(settings: settings, home: home,
                                          activitySources: [source])
        await environment.refreshLocalInsights()
        let before = await source.scanCount
        XCTAssertEqual(before, 1, "sanity: it was scanning")

        await environment.setActivityBreakdownEnabled(false)

        let after = await source.scanCount
        XCTAssertEqual(after, before,
                       "the opt-out must read the flag it just wrote")
    }

    /// With nobody left to read them, the scanners are cleared exactly once.
    func testDisablingBothFeaturesResetsTheSharedScanners() async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let source = CountingEvidenceSource(provider: .claude)
        let settings = store()
        settings.activityBreakdownEnabled = true
        settings.spikeGuardEnabled = true
        let environment = try environment(settings: settings, home: home,
                                          activitySources: [source])
        await environment.refreshLocalInsights()
        await environment.setActivityBreakdownEnabled(false)

        await environment.setSpikeGuardEnabled(false)

        let resets = await source.resetCount
        XCTAssertEqual(resets, 1)
        let afterwards = await source.scanCount
        await environment.refreshLocalInsights()
        let idle = await source.scanCount
        XCTAssertEqual(idle, afterwards,
                       "with both consents off nothing is read at all")
    }

    func testTogglingEvidenceOffClearsEvidenceDerivedFields() async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let settings = store()
        let environment = try environment(settings: settings, home: home)
        await environment.setSessionEvidenceEnabled(true)
        XCTAssertFalse(environment.context.unusedServers.isEmpty, "sanity: evidence ran")

        await environment.setSessionEvidenceEnabled(false)

        XCTAssertFalse(settings.sessionEvidenceEnabled)
        XCTAssertTrue(environment.context.unusedServers.isEmpty,
            "with evidence off nothing may be called unused")
    }
}
