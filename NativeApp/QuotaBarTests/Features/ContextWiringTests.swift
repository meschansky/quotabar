import XCTest
@testable import QuotaBar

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

    private func environment(settings: SettingsStore, home: URL) throws -> AppEnvironment {
        AppEnvironment(settings: settings,
                      history: try HistoryStore(path: ":memory:"),
                      providers: [],
                      homeDirectory: home)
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

    /// The gate is proven by behaviour, not by the flag: with activity off the
    /// coordinator publishes `.disabled` and no breakdown exists to read.
    func testActivityScanningDoesNotRunWhileOptedOut() async throws {
        let home = try homeWithTranscript()
        defer { ContextHomeFixture.remove(home) }

        let environment = try environment(settings: store(), home: home)
        await environment.refreshActivity()

        XCTAssertTrue(environment.activity.breakdowns.isEmpty)
        XCTAssertNil(environment.activity.lastScanSucceeded)
        XCTAssertFalse(environment.activity.providerStates.values.contains {
            $0 != .disabled
        })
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
