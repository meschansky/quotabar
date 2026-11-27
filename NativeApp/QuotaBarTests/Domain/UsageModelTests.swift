import XCTest
@testable import QuotaBar

final class UsageModelTests: XCTestCase {

    // MARK: - Fixture loading

    private func fixtureData(_ name: String) throws -> Data {
        let bundle = Bundle(for: type(of: self))
        let url = try XCTUnwrap(
            bundle.url(forResource: name, withExtension: "json"),
            "fixture \(name).json is not in the test bundle"
        )
        return try Data(contentsOf: url)
    }

    private func snapshots() throws -> [UsageSnapshot] {
        try JSONDecoder.llmUsage.decode([UsageSnapshot].self,
                                        from: fixtureData("provider-snapshots"))
    }

    private func snapshot(_ provider: ProviderID,
                          status: ProviderStatus = .ok) throws -> UsageSnapshot {
        let all = try snapshots()
        return try XCTUnwrap(all.first { $0.provider == provider && $0.status == status })
    }

    // MARK: - Provider identity

    func testProviderIDRawValuesAreStable() {
        XCTAssertEqual(ProviderID.allCases.map(\.rawValue),
                       ["claude", "codex", "grok", "gemini", "opendesign",
                        "kimi", "kiro", "qwen", "copilot"])
        XCTAssertEqual(ProviderID.claude.displayName, "Claude")
        XCTAssertEqual(ProviderID.codex.displayName, "Codex")
        XCTAssertEqual(ProviderID.grok.displayName, "Grok")
        XCTAssertEqual(ProviderID.gemini.displayName, "Gemini")
        XCTAssertEqual(ProviderID.qwen.displayName, "Qwen Coding Plan")
        XCTAssertEqual(ProviderID.copilot.displayName, "GitHub Copilot")
    }

    func testProviderUsageProvenanceNamesHowEachNumberWasObtained() {
        XCTAssertEqual(ProviderID.allCases.map(\.usageProvenance),
                       ["measured", "measured", "from logs", "estimated", "measured",
                        "unavailable", "unavailable", "unavailable", "unavailable"])
    }

    // The Python implementation writes "Claude"/"Codex"/… into state.json and
    // history.jsonl, so decoding has to accept the capitalised spelling.
    func testProviderIDDecodesCaseInsensitively() throws {
        let decoded = try JSONDecoder.llmUsage.decode(
            [ProviderID].self,
            from: Data(#"["Claude","codex","GROK","Gemini"]"#.utf8)
        )
        XCTAssertEqual(decoded, [.claude, .codex, .grok, .gemini])
    }

    func testUnknownProviderIsRejected() {
        XCTAssertThrowsError(
            try JSONDecoder.llmUsage.decode([ProviderID].self,
                                            from: Data(#"["cursor"]"#.utf8))
        )
    }

    // MARK: - Snapshot decoding

    func testClaudeSnapshotHasFiveHourAndWeekWindows() throws {
        let claude = try snapshot(.claude)
        XCTAssertEqual(claude.windows.map(\.label), ["5h", "week", "opus"])
        XCTAssertEqual(claude.window(labelled: "5h")?.usedPercent, 41.0)
        XCTAssertEqual(claude.window(labelled: "week")?.usedPercent, 63.5)
        XCTAssertFalse(claude.windows.contains { $0.approximate })
    }

    func testCodexSnapshotHasFiveHourAndWeekWindows() throws {
        let codex = try snapshot(.codex)
        XCTAssertEqual(codex.windows.map(\.label), ["5h", "week"])
        XCTAssertEqual(codex.detail, "as of 2h ago")
    }

    func testGrokSnapshotHasOnlyAWeekWindow() throws {
        let grok = try snapshot(.grok)
        XCTAssertEqual(grok.windows.map(\.label), ["week"])
        XCTAssertEqual(grok.window(labelled: "week")?.usedPercent, 55.0)
    }

    func testGeminiSnapshotHasAnApproximateDayWindow() throws {
        let gemini = try snapshot(.gemini)
        let day = try XCTUnwrap(gemini.windows.first)
        XCTAssertEqual(day.label, "~day")
        XCTAssertTrue(day.approximate)
        XCTAssertTrue(gemini.isApproximate)
    }

    func testEveryWindowCarriesAResetTime() throws {
        for snapshot in try snapshots() where snapshot.status == .ok {
            for window in snapshot.windows {
                XCTAssertNotNil(window.resetsAt, "\(snapshot.provider) \(window.label)")
            }
        }
    }

    // "not_connected" is the spelling the Python cache already contains.
    func testLegacyStatusSpellingsDecode() throws {
        let statuses = try snapshots().map(\.status)
        XCTAssertTrue(statuses.contains(.notConnected))
        XCTAssertTrue(statuses.contains(.error))
        XCTAssertTrue(statuses.contains(.stale))
        XCTAssertEqual(ProviderStatus.notConnected.rawValue, "not_connected")
    }

    func testOnlyOkAndStaleSnapshotsCarryUsage() throws {
        for snapshot in try snapshots() {
            if snapshot.hasUsableUsage {
                XCTAssertFalse(snapshot.windows.isEmpty)
            }
        }
        let broken = try snapshot(.grok, status: .error)
        XCTAssertFalse(broken.hasUsableUsage)
        XCTAssertTrue(broken.windows.isEmpty)
    }

    // MARK: - Window identity

    func testWindowIdentityCombinesLabelAndReset() {
        let reset = Date(timeIntervalSince1970: 1_785_715_200)
        let window = UsageWindow(label: "5h", usedPercent: 12,
                                 resetsAt: reset, approximate: false)
        XCTAssertEqual(window.id, "5h|1785715200.0")

        let never = UsageWindow(label: "week", usedPercent: 12,
                                resetsAt: nil, approximate: false)
        XCTAssertEqual(never.id, "week|0.0")
    }

    func testSpokenWindowNamesAreSharedAcrossPresentationSurfaces() {
        let reset = Date(timeIntervalSince1970: 1_785_715_200)
        let labels = ["5h", "week", "opus", "~day"]
        let names = labels.map {
            UsageWindow(label: $0, usedPercent: 20, resetsAt: reset,
                        approximate: $0.hasPrefix("~")).spokenName
        }
        XCTAssertEqual(names,
                       ["5-hour window", "weekly window", "Opus window", "daily window"])
    }

    // MARK: - Forecast projection

    func testProjectedPercentIsNilWhileForecastIsGathering() {
        let forecast = UsageForecast(
            label: "5h", usedPercent: 40, rate: 10, resetsAt: nil,
            state: .gathering, emptyIn: nil, resetIn: 3_600,
            sparePercent: nil, leadTime: nil, safeRate: nil)
        XCTAssertNil(forecast.projectedPercent)
    }

    func testProjectedPercentIsNilWithoutAMeasuredRate() {
        let forecast = UsageForecast(
            label: "5h", usedPercent: 40, rate: nil, resetsAt: nil,
            state: .safe, emptyIn: nil, resetIn: 3_600,
            sparePercent: 60, leadTime: nil, safeRate: nil)
        XCTAssertNil(forecast.projectedPercent)
    }

    func testProjectedPercentUsesRateAndTimeRemaining() {
        let forecast = UsageForecast(
            label: "5h", usedPercent: 40, rate: 6.5, resetsAt: nil,
            state: .safe, emptyIn: nil, resetIn: 7_200,
            sparePercent: 47, leadTime: nil, safeRate: nil)
        XCTAssertEqual(forecast.projectedPercent, 53)
    }

    func testProjectedPercentIsClampedAtOneHundred() {
        let forecast = UsageForecast(
            label: "5h", usedPercent: 95, rate: 20, resetsAt: nil,
            state: .unsafe, emptyIn: 900, resetIn: 3_600,
            sparePercent: nil, leadTime: 2_700, safeRate: nil)
        XCTAssertEqual(forecast.projectedPercent, 100)
    }

    func testProjectedPercentAddsNoEncodedForecastKey() throws {
        let forecast = UsageForecast(
            label: "5h", usedPercent: 40, rate: 6.5, resetsAt: nil,
            state: .safe, emptyIn: nil, resetIn: 7_200,
            sparePercent: 47, leadTime: nil, safeRate: nil)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder.llmUsage.encode(forecast))
                as? [String: Any])
        XCTAssertEqual(Set(object.keys),
                       ["label", "used_pct", "rate", "state", "reset_in", "spare_pct"])
        XCTAssertNil(object["projectedPercent"])
        XCTAssertNil(object["projected_percent"])
    }

    // MARK: - Activity samples

    // One verbatim line from ~/.cache/llm-usage/history.jsonl.
    func testActivitySampleDecodesALegacyHistoryLine() throws {
        let line = #"{"ts": 1785715200.0, "provider": "Claude", "label": "5h", "used_pct": 41.5, "resets_at": 1785722400.0}"#
        let sample = try JSONDecoder.llmUsage.decode(ActivitySample.self,
                                                     from: Data(line.utf8))
        XCTAssertEqual(sample.provider, .claude)
        XCTAssertEqual(sample.label, "5h")
        XCTAssertEqual(sample.usedPercent, 41.5)
        XCTAssertEqual(sample.timestamp, Date(timeIntervalSince1970: 1_785_715_200))
        XCTAssertEqual(sample.resetsAt, Date(timeIntervalSince1970: 1_785_722_400))
    }

    func testActivitySampleAcceptsAMissingResetTime() throws {
        let line = #"{"ts": 1785715200.0, "provider": "Grok", "label": "week", "used_pct": 3.0, "resets_at": null}"#
        let sample = try JSONDecoder.llmUsage.decode(ActivitySample.self,
                                                     from: Data(line.utf8))
        XCTAssertNil(sample.resetsAt)
        XCTAssertEqual(sample.provider, .grok)
    }

    func testSampleRoundTripsThroughEncoding() throws {
        let sample = ActivitySample(timestamp: Date(timeIntervalSince1970: 1_785_715_200),
                                    provider: .codex, label: "week",
                                    usedPercent: 22.5,
                                    resetsAt: Date(timeIntervalSince1970: 1_786_000_000))
        let data = try JSONEncoder.llmUsage.encode(sample)
        let back = try JSONDecoder.llmUsage.decode(ActivitySample.self, from: data)
        XCTAssertEqual(back, sample)
    }

    // MARK: - Advisor model decoding

    // Task 3 asserts these values; here we only prove the advisor domain types
    // can carry every shape the reference implementation emits.
    func testAdvisorCaseFixtureDecodesIntoDomainTypes() throws {
        let cases = try JSONDecoder.llmUsage.decode(
            AdvisorCaseFile.self, from: fixtureData("advisor-cases")
        )
        XCTAssertFalse(cases.forecast.isEmpty)
        XCTAssertFalse(cases.verdict.isEmpty)
        XCTAssertFalse(cases.buildAdvisor.isEmpty)

        let states = Set(cases.forecast.map(\.expected.state))
        XCTAssertEqual(states, [.gathering, .safe, .tight, .unsafe],
                       "fixtures must exercise every forecast state")

        let verdicts = Set(cases.verdict.map(\.expected))
        XCTAssertEqual(verdicts, [.unknown, .cancel, .downgrade, .keep, .upgrade],
                       "fixtures must exercise every subscription verdict")

        let advisor = try XCTUnwrap(cases.buildAdvisor.first).expected
        XCTAssertEqual(advisor.ranked.map(\.provider), [.codex, .gemini, .claude])
        // Claude's week window is nearly spent with its reset days away.
        XCTAssertEqual(advisor.readiness[.claude]?[.longRun], .notReady)
        XCTAssertEqual(advisor.readiness[.claude]?[.feature], .ready)
        XCTAssertEqual(advisor.readiness[.codex]?[.longRun], .ready)
        XCTAssertEqual(Set(advisor.subscriptions.map(\.provider)),
                       [.claude, .codex, .grok, .gemini],
                       "the Python reference fixtures cover the original providers")
    }

    func testTaskSizesCoverEveryPercentile() {
        XCTAssertEqual(TaskSize.allCases.map(\.rawValue),
                       ["quick fix", "feature", "long run"])
        XCTAssertEqual(TaskSize.quickFix.percentile, 25)
        XCTAssertEqual(TaskSize.feature.percentile, 50)
        XCTAssertEqual(TaskSize.longRun.percentile, 90)
    }
}
