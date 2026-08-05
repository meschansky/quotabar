import XCTest
@testable import QuotaBar

final class DiagnosticsExporterTests: XCTestCase {

    private let exporter = DiagnosticsExporter()
    private let now = Date(timeIntervalSince1970: 1_785_715_200)
    private var settings: SettingsStore!
    private var suiteName: String!

    /// Every one of these must be impossible to find in an exported report.
    private let forbidden = [
        "accessToken", "refreshToken", "Authorization", "Bearer",
        "sk-ant-oat01-FIXTURE-SECRET", "biswajitbastia@example.com",
        "/Users/someone",
    ]

    override func setUpWithError() throws {
        suiteName = "diagnostics-\(UUID().uuidString)"
        settings = SettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
    }

    override func tearDownWithError() throws {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    private func assertClean(_ text: String, file: StaticString = #filePath,
                             line: UInt = #line) {
        for term in forbidden {
            XCTAssertFalse(text.localizedCaseInsensitiveContains(term),
                           "leaked \"\(term)\" in: \(text)", file: file, line: line)
        }
    }

    // MARK: - Redaction

    func testCredentialsAreRemovedAlongWithTheirKeys() {
        let leaky = """
        request failed: Authorization: Bearer sk-ant-oat01-FIXTURE-SECRET-MARKER \
        accessToken="sk-ant-oat01-FIXTURE-SECRET" refreshToken: abc123def
        """
        let clean = DiagnosticsExporter.redact(leaky, homeDirectory: "/Users/someone")
        assertClean(clean)
        XCTAssertTrue(clean.contains("request failed"), "context should survive")
    }

    func testEmailAddressesAreRemoved() {
        let clean = DiagnosticsExporter.redact(
            "logged in as biswajitbastia@example.com on device",
            homeDirectory: "/Users/someone")
        assertClean(clean)
        XCTAssertTrue(clean.contains("logged in as"))
        XCTAssertTrue(clean.contains("on device"))
    }

    func testTheHomeDirectoryBecomesATilde() {
        let clean = DiagnosticsExporter.redact(
            "could not read /Users/someone/.grok/logs/unified.jsonl",
            homeDirectory: "/Users/someone")
        assertClean(clean)
        XCTAssertTrue(clean.contains("~/.grok/logs/unified.jsonl"),
                      "the path should stay legible: \(clean)")
    }

    /// A path under a *different* user's home must not survive either.
    func testAnyUsersHomePathIsRemoved() {
        let clean = DiagnosticsExporter.redact(
            "opened /Users/someone/Projects/secret-client/file.txt",
            homeDirectory: "/Users/other")
        assertClean(clean)
        XCTAssertFalse(clean.contains("secret-client"))
    }

    func testRedactingIsIdempotent() {
        let once = DiagnosticsExporter.redact("accessToken=abc", homeDirectory: "/Users/x")
        let twice = DiagnosticsExporter.redact(once, homeDirectory: "/Users/x")
        XCTAssertEqual(once, twice)
    }

    func testHarmlessTextIsLeftAlone() {
        let text = "codex CLI not found"
        XCTAssertEqual(DiagnosticsExporter.redact(text, homeDirectory: "/Users/x"), text)
    }

    // MARK: - Report contents

    private func snapshots() -> [UsageSnapshot] {
        [
            UsageSnapshot(provider: .claude,
                          windows: [UsageWindow(label: "5h", usedPercent: 41,
                                                resetsAt: now, approximate: false)],
                          status: .ok, detail: "",
                          fetchedAt: now.addingTimeInterval(-120)),
            UsageSnapshot(provider: .codex, windows: [], status: .error,
                          detail: "Authorization: Bearer sk-ant-oat01-FIXTURE-SECRET",
                          fetchedAt: now),
            UsageSnapshot(provider: .grok, windows: [], status: .notConnected,
                          detail: "could not read /Users/someone/.grok/logs/x.jsonl",
                          fetchedAt: now),
        ]
    }

    func testAnExportedReportCarriesNoSecrets() throws {
        settings.plans = [.claude: SubscriptionPlan(name: "Max 20x",
                                                    monthlyCost: 200, currency: "USD")]
        let report = exporter.makeReport(snapshots: snapshots(), settings: settings,
                                         historySampleCount: 685, now: now)
        let json = String(decoding: try exporter.json(for: report), as: UTF8.self)
        assertClean(json)
    }

    func testContinuityExportsOnlyConsentBooleansNeverHandoffContent() throws {
        settings.continuityEnabled = true
        settings.continuityAlertsEnabled = false
        let markers = [
            "USER-PROMPT-MARKER-xyz",
            "ASSISTANT-TEXT-MARKER-xyz",
            "/tmp/continuity-fixture-project",
            "branch-continuity-mode",
            "Parser.swift",
            "feat: secret commit subject",
            "sk-abcdefghijklmnopqrstuvwxyz123456",
        ]
        // Markers represent what a handoff pack might hold — none may appear.
        let report = exporter.makeReport(snapshots: snapshots(), settings: settings,
                                         historySampleCount: 10, now: now)
        let json = String(decoding: try exporter.json(for: report), as: UTF8.self)
        for marker in markers {
            XCTAssertFalse(json.contains(marker), "leaked \(marker)")
        }
        XCTAssertTrue(report.settings.continuityEnabled)
        XCTAssertFalse(report.settings.continuityAlertsEnabled)
        XCTAssertFalse(json.contains("lastSuggestionID"))
        XCTAssertFalse(json.contains("sessionCount"))
        XCTAssertFalse(json.contains("targetProvider"))
    }

    /// Spike Guard exports health and consent only. Everything a spike actually
    /// knows — the provider, the window, the rate, the multiple, the event, and
    /// above all the projects — has to be absent from a file the user may email.
    func testSpikeGuardExportsOnlyAggregateHealth() throws {
        settings.spikeGuardEnabled = true
        let report = exporter.makeReport(
            snapshots: snapshots(), settings: settings, historySampleCount: 10,
            now: now,
            spikeGuardPhases: [.active, .watching, .watching],
            spikeGuardRefreshSucceeded: true)
        let json = String(decoding: try exporter.json(for: report), as: UTF8.self)

        XCTAssertTrue(json.contains("spikeGuard"))
        XCTAssertEqual(report.spikeGuard.enabled, true)
        XCTAssertEqual(report.spikeGuard.lastRefreshSucceeded, true)
        XCTAssertEqual(report.spikeGuard.stateCounts, ["active": 1, "watching": 2])
        XCTAssertEqual(report.spikeGuard.activeEventCount, 1)

        for forbidden in ["RepWiser", "project", "session", "observedRate",
                          "observed_rate", "multiplier", "eventID", "event_id",
                          "buildEdit", "remindAt"] {
            XCTAssertFalse(json.localizedCaseInsensitiveContains(forbidden),
                           "leaked \(forbidden)")
        }
    }

    /// With the feature off, the export says so and nothing else — an absent
    /// refresh result must not read as a failed one.
    func testSpikeGuardExportsNothingWhileOptedOut() throws {
        let report = exporter.makeReport(
            snapshots: snapshots(), settings: settings, historySampleCount: 10,
            now: now, spikeGuardPhases: [.active],
            spikeGuardRefreshSucceeded: false)

        XCTAssertFalse(report.spikeGuard.enabled)
        XCTAssertNil(report.spikeGuard.lastRefreshSucceeded)
        XCTAssertTrue(report.spikeGuard.stateCounts.isEmpty)
        XCTAssertEqual(report.spikeGuard.activeEventCount, 0)
    }

    func testTheReportSaysWhatIsWrongWithoutSayingWhy() throws {
        settings.replaceProviderSelection(enabled: [.claude, .codex],
                                          primary: .claude)
        let report = exporter.makeReport(snapshots: snapshots(), settings: settings,
                                         historySampleCount: 685, now: now,
                                         discoveryStates: [
                                            .claude: .installedAndReady,
                                            .kimi: .usageIntegrationUnsupported,
                                         ])
        XCTAssertEqual(report.supportedProviders,
                       ProviderID.allCases.map(\.rawValue))
        XCTAssertEqual(report.enabledProviders, ["claude", "codex"])
        XCTAssertEqual(report.primaryProvider, "claude")
        XCTAssertEqual(report.discoveryStates["claude"], "Ready")
        XCTAssertEqual(report.discoveryStates["kimi"], "Unsupported")
        XCTAssertEqual(report.providers.count, ProviderCatalog.entries.count,
                       "every catalog provider is accounted for")

        let claude = try XCTUnwrap(report.providers.first { $0.provider == "claude" })
        XCTAssertEqual(claude.status, "ok")
        XCTAssertEqual(claude.windowLabels, ["5h"])
        XCTAssertTrue(claude.sourceAvailable)
        XCTAssertEqual(claude.lastSuccessAgeSeconds, 120)

        let codex = try XCTUnwrap(report.providers.first { $0.provider == "codex" })
        XCTAssertEqual(codex.status, "error")
        XCTAssertFalse(codex.sourceAvailable)
        XCTAssertNil(codex.lastSuccessAgeSeconds, "a failure has no success age")
        assertClean(codex.detail)

        let gemini = try XCTUnwrap(report.providers.first { $0.provider == "gemini" })
        XCTAssertEqual(gemini.status, "absent", "a provider that never ran says so")

        let kimi = try XCTUnwrap(report.providers.first { $0.provider == "kimi" })
        XCTAssertEqual(kimi.status, "unsupported")
        XCTAssertFalse(kimi.adapterAvailable)
        XCTAssertFalse(kimi.sourceAvailable)
    }

    /// Usage percentages are the user's own data and are not support material.
    func testTheReportCarriesNoUsagePercentages() throws {
        let report = exporter.makeReport(snapshots: snapshots(), settings: settings,
                                         historySampleCount: 685, now: now)
        let json = String(decoding: try exporter.json(for: report), as: UTF8.self)
        XCTAssertFalse(json.contains("41"), "usage percentages must not be exported")
    }

    func testPlanPricesAreCountedNotListed() throws {
        settings.plans = [
            .claude: SubscriptionPlan(name: "Max 20x", monthlyCost: 200,
                                      currency: "USD"),
            .codex: SubscriptionPlan(name: "Plus", monthlyCost: 20, currency: "USD"),
        ]
        let report = exporter.makeReport(snapshots: snapshots(), settings: settings,
                                         historySampleCount: 0, now: now)
        XCTAssertEqual(report.settings.configuredPlanCount, 2)
        let json = String(decoding: try exporter.json(for: report), as: UTF8.self)
        XCTAssertFalse(json.contains("Max 20x"))
        XCTAssertFalse(json.contains("200"))
    }

    func testTheReportIncludesEnoughToTriageAProblem() throws {
        let report = exporter.makeReport(snapshots: snapshots(), settings: settings,
                                         historySampleCount: 685, now: now,
                                         systemVersion: "Version 14.5 (Build 23F79)")
        XCTAssertEqual(report.systemVersion, "Version 14.5 (Build 23F79)")
        XCTAssertTrue(["arm64", "x86_64", "unknown"].contains(report.architecture))
        XCTAssertEqual(report.historySampleCount, 685)
        XCTAssertEqual(report.settings.refreshIntervalSeconds, 300)
        XCTAssertEqual(report.generatedAt, now)
    }

    /// Diagnostics may say whether the feature is on and whether its last scan
    /// worked — nothing else. Categories, coverage, percentages, segment
    /// counts, and every source identifier stay out of the export.
    func testActivityDiagnosticsCarryConsentAndHealthOnly() throws {
        settings.activityBreakdownEnabled = true
        let report = exporter.makeReport(snapshots: snapshots(), settings: settings,
                                         historySampleCount: 1, now: now,
                                         activityLastScanSucceeded: false)

        XCTAssertTrue(report.settings.activityBreakdownEnabled)
        XCTAssertEqual(report.settings.activityLastScanSucceeded, false)

        let json = String(decoding: try exporter.json(for: report), as: UTF8.self)
        for forbidden in ["build_edit", "debug_test", "unclassified", "coverage",
                          "segment", "quota_delta", "SENTINEL", ".jsonl",
                          "Build & edit"] {
            XCTAssertFalse(json.contains(forbidden), "diagnostics leaked \(forbidden)")
        }
    }

    func testActivityScanHealthIsAbsentWhenTheFeatureIsOff() throws {
        let report = exporter.makeReport(snapshots: snapshots(), settings: settings,
                                         historySampleCount: 1, now: now)

        XCTAssertFalse(report.settings.activityBreakdownEnabled)
        XCTAssertNil(report.settings.activityLastScanSucceeded)
    }

    func testTheExportIsReadableBeforeItIsSent() throws {
        let report = exporter.makeReport(snapshots: snapshots(), settings: settings,
                                         historySampleCount: 1, now: now)
        let json = String(decoding: try exporter.json(for: report), as: UTF8.self)
        XCTAssertTrue(json.contains("\n"), "pretty-printed so the user can read it")
        XCTAssertTrue(json.contains("\"providers\""))
    }
}
