import XCTest
@testable import QuotaBar

final class ContinuitySuggestionEngineTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_840_000) // 2026-08-04 12:00 UTC
    private let engine = ContinuitySuggestionEngine()

    // MARK: - Happy path

    func testRecentUnsafeClaudeSuggestsMeasuredReadyCodex() throws {
        let session = HandoffSessionSummary(
            id: ContinuityFingerprint.make(["claude-1"]), provider: .claude,
            projectName: "project", modifiedAt: now.addingTimeInterval(-60),
            hasUserText: true, hasAssistantText: true)
        var advisor = AdvisorSummary()
        advisor.taskSizes = [.quickFix: 0.5, .feature: 2, .longRun: 5]
        advisor.readiness = [
            .claude: [.feature: .notReady],
            .codex: [.feature: .ready],
        ]
        advisor.ranked = [
            RankedProvider(provider: .codex, capacityHours: 7.8,
                           approximate: false, estimated: false),
        ]

        let result = ContinuitySuggestionEngine().suggest(
            sessions: [session], forecasts: [:], advisor: advisor,
            enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected], now: now)

        XCTAssertEqual(result?.source, .claude)
        XCTAssertEqual(result?.target, .codex)
        XCTAssertEqual(result?.sessionID, session.id)
        XCTAssertEqual(result?.reason, .cannotFitTypicalFeature)
        XCTAssertEqual(result?.targetCapacityHours, 7.8)
        XCTAssertEqual(result?.targetRateEstimated, false)
    }

    func testForecastUnsafeUsesRunningOutReasonWithLeadTime() {
        let session = recentSession(provider: .claude, idParts: ["claude-forecast"])
        let forecast = makeForecast(state: .unsafe, emptyIn: 24 * 60, leadTime: 30 * 60)
        var advisor = readyAdvisor(source: .claude, target: .codex)

        let result = engine.suggest(
            sessions: [session],
            forecasts: [.claude: [forecast]],
            advisor: advisor,
            enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected],
            now: now)

        XCTAssertEqual(result?.reason, .forecastRunningOut(emptyIn: 24 * 60, leadTime: 30 * 60))
        XCTAssertEqual(result?.target, .codex)
    }

    // MARK: - Session recency boundaries

    func testSourceSessionOlderThan15MinutesReturnsNil() {
        let session = HandoffSessionSummary(
            id: ContinuityFingerprint.make(["old"]),
            provider: .claude,
            projectName: "project",
            modifiedAt: now.addingTimeInterval(-(15 * 60 + 1)),
            hasUserText: true,
            hasAssistantText: true)
        let result = engine.suggest(
            sessions: [session],
            forecasts: [:],
            advisor: readyAdvisor(source: .claude, target: .codex),
            enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected],
            now: now)
        XCTAssertNil(result)
    }

    func testExact15MinuteBoundaryIsEligible() {
        let session = HandoffSessionSummary(
            id: ContinuityFingerprint.make(["boundary"]),
            provider: .claude,
            projectName: "project",
            modifiedAt: now.addingTimeInterval(-(15 * 60)),
            hasUserText: true,
            hasAssistantText: true)
        let result = engine.suggest(
            sessions: [session],
            forecasts: [:],
            advisor: readyAdvisor(source: .claude, target: .codex),
            enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected],
            now: now)
        XCTAssertEqual(result?.sessionID, session.id)
        XCTAssertEqual(result?.target, .codex)
    }

    func testFutureModifiedAtIsExcluded() {
        let session = HandoffSessionSummary(
            id: ContinuityFingerprint.make(["future"]),
            provider: .claude,
            projectName: "project",
            modifiedAt: now.addingTimeInterval(1),
            hasUserText: true,
            hasAssistantText: true)
        let result = engine.suggest(
            sessions: [session],
            forecasts: [:],
            advisor: readyAdvisor(source: .claude, target: .codex),
            enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected],
            now: now)
        XCTAssertNil(result)
    }

    func testNewestEligibleSessionWins() {
        let older = HandoffSessionSummary(
            id: ContinuityFingerprint.make(["older"]),
            provider: .claude,
            projectName: "a",
            modifiedAt: now.addingTimeInterval(-120),
            hasUserText: true,
            hasAssistantText: true)
        let newer = HandoffSessionSummary(
            id: ContinuityFingerprint.make(["newer"]),
            provider: .claude,
            projectName: "b",
            modifiedAt: now.addingTimeInterval(-30),
            hasUserText: true,
            hasAssistantText: true)
        let result = engine.suggest(
            sessions: [older, newer],
            forecasts: [:],
            advisor: readyAdvisor(source: .claude, target: .codex),
            enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected],
            now: now)
        XCTAssertEqual(result?.sessionID, newer.id)
    }

    func testNoSessionsReturnsNil() {
        let result = engine.suggest(
            sessions: [],
            forecasts: [:],
            advisor: readyAdvisor(source: .claude, target: .codex),
            enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected],
            now: now)
        XCTAssertNil(result)
    }

    // MARK: - Source risk gating

    func testSourceSafeWithReadyFeatureReturnsNil() {
        let session = recentSession(provider: .claude, idParts: ["safe"])
        var advisor = AdvisorSummary()
        advisor.readiness = [
            .claude: [.feature: .ready],
            .codex: [.feature: .ready],
        ]
        advisor.ranked = [
            RankedProvider(provider: .codex, capacityHours: 7.8,
                           approximate: false, estimated: false),
        ]
        let forecast = makeForecast(state: .safe, emptyIn: nil, leadTime: nil)
        let result = engine.suggest(
            sessions: [session],
            forecasts: [.claude: [forecast]],
            advisor: advisor,
            enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected],
            now: now)
        XCTAssertNil(result)
    }

    // MARK: - Target filtering

    func testTargetDisconnectedIsSkipped() {
        let session = recentSession(provider: .claude, idParts: ["disc"])
        let result = engine.suggest(
            sessions: [session],
            forecasts: [:],
            advisor: readyAdvisor(source: .claude, target: .codex),
            enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .notInstalled],
            now: now)
        XCTAssertNil(result)
    }

    func testTargetDisabledIsSkipped() {
        let session = recentSession(provider: .claude, idParts: ["dis"])
        let result = engine.suggest(
            sessions: [session],
            forecasts: [:],
            advisor: readyAdvisor(source: .claude, target: .codex),
            enabledProviders: [.claude],
            connectionStates: [.claude: .connected, .codex: .connected],
            now: now)
        XCTAssertNil(result)
    }

    func testApproximateTargetIsNeverChosen() {
        let session = recentSession(provider: .claude, idParts: ["approx"])
        var advisor = AdvisorSummary()
        advisor.readiness = [
            .claude: [.feature: .notReady],
            .gemini: [.feature: .ready],
            .codex: [.feature: .ready],
        ]
        advisor.ranked = [
            RankedProvider(provider: .gemini, capacityHours: 20,
                           approximate: true, estimated: false),
            RankedProvider(provider: .codex, capacityHours: 7.8,
                           approximate: false, estimated: false),
        ]
        let result = engine.suggest(
            sessions: [session],
            forecasts: [:],
            advisor: advisor,
            enabledProviders: [.claude, .gemini, .codex],
            connectionStates: [
                .claude: .connected, .gemini: .connected, .codex: .connected,
            ],
            now: now)
        XCTAssertEqual(result?.target, .codex)
        XCTAssertNotEqual(result?.target, .gemini)
    }

    func testTargetReadinessUnknownIsSkipped() {
        let session = recentSession(provider: .claude, idParts: ["unk"])
        var advisor = AdvisorSummary()
        advisor.readiness = [
            .claude: [.feature: .notReady],
            .codex: [.feature: .unknown],
        ]
        advisor.ranked = [
            RankedProvider(provider: .codex, capacityHours: 7.8,
                           approximate: false, estimated: false),
        ]
        let result = engine.suggest(
            sessions: [session],
            forecasts: [:],
            advisor: advisor,
            enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected],
            now: now)
        XCTAssertNil(result)
    }

    func testSameProviderTargetIsExcluded() {
        let session = recentSession(provider: .claude, idParts: ["same"])
        var advisor = AdvisorSummary()
        advisor.readiness = [
            .claude: [.feature: .notReady],
        ]
        advisor.ranked = [
            RankedProvider(provider: .claude, capacityHours: 1,
                           approximate: false, estimated: false),
        ]
        let result = engine.suggest(
            sessions: [session],
            forecasts: [:],
            advisor: advisor,
            enabledProviders: [.claude],
            connectionStates: [.claude: .connected],
            now: now)
        XCTAssertNil(result)
    }

    func testEstimatedTargetIsAllowedWhenQuotaIsAuthoritative() {
        let session = recentSession(provider: .claude, idParts: ["est"])
        var advisor = AdvisorSummary()
        advisor.readiness = [
            .claude: [.feature: .notReady],
            .codex: [.feature: .ready],
        ]
        advisor.ranked = [
            RankedProvider(provider: .codex, capacityHours: 5.0,
                           approximate: false, estimated: true),
        ]
        let result = engine.suggest(
            sessions: [session],
            forecasts: [:],
            advisor: advisor,
            enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected],
            now: now)
        XCTAssertEqual(result?.target, .codex)
        XCTAssertEqual(result?.targetRateEstimated, true)
        XCTAssertEqual(result?.targetCapacityHours, 5.0)
    }

    func testWalksRankedOrderPreferringFirstEligibleTarget() {
        let session = recentSession(provider: .claude, idParts: ["rank"])
        var advisor = AdvisorSummary()
        advisor.readiness = [
            .claude: [.feature: .notReady],
            .grok: [.feature: .ready],
            .codex: [.feature: .ready],
        ]
        advisor.ranked = [
            RankedProvider(provider: .grok, capacityHours: 3.0,
                           approximate: false, estimated: false),
            RankedProvider(provider: .codex, capacityHours: 7.8,
                           approximate: false, estimated: false),
        ]
        let result = engine.suggest(
            sessions: [session],
            forecasts: [:],
            advisor: advisor,
            enabledProviders: [.claude, .grok, .codex],
            connectionStates: [
                .claude: .connected, .grok: .connected, .codex: .connected,
            ],
            now: now)
        XCTAssertEqual(result?.target, .grok)
    }

    func testDisabledSourceProviderReturnsNil() {
        let session = recentSession(provider: .claude, idParts: ["src-off"])
        let result = engine.suggest(
            sessions: [session],
            forecasts: [:],
            advisor: readyAdvisor(source: .claude, target: .codex),
            enabledProviders: [.codex],
            connectionStates: [.claude: .connected, .codex: .connected],
            now: now)
        XCTAssertNil(result)
    }

    func testDisconnectedSourceProviderReturnsNil() {
        let session = recentSession(provider: .claude, idParts: ["src-disc"])
        let result = engine.suggest(
            sessions: [session],
            forecasts: [:],
            advisor: readyAdvisor(source: .claude, target: .codex),
            enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .needsLogin("login"), .codex: .connected],
            now: now)
        XCTAssertNil(result)
    }

    // MARK: - Stability and fingerprints

    func testResultIsStableAcrossRepeatedCalls() {
        let session = recentSession(provider: .claude, idParts: ["stable"])
        let advisor = readyAdvisor(source: .claude, target: .codex)
        let first = engine.suggest(
            sessions: [session], forecasts: [:], advisor: advisor,
            enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected], now: now)
        let second = engine.suggest(
            sessions: [session], forecasts: [:], advisor: advisor,
            enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected], now: now)
        XCTAssertEqual(first, second)
        XCTAssertNotNil(first)
    }

    func testFingerprintsAreDeterministicLowercaseHexWithoutPlaintextInputs() {
        let provider = "claude"
        let path = "/tmp/secret-project/session.jsonl"
        let sessionID = "vendor-session-abc"
        let first = ContinuityFingerprint.make([provider, path, sessionID])
        let second = ContinuityFingerprint.make([provider, path, sessionID])
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.count, 64)
        XCTAssertTrue(first.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        XCTAssertFalse(first.contains(provider))
        XCTAssertFalse(first.contains(path))
        XCTAssertFalse(first.contains(sessionID))
        XCTAssertFalse(first.contains("secret"))
        XCTAssertFalse(first.contains("vendor-session"))
    }

    func testSuggestionIDIsFingerprintOfSessionAndTarget() {
        let session = recentSession(provider: .claude, idParts: ["id-check"])
        let result = engine.suggest(
            sessions: [session],
            forecasts: [:],
            advisor: readyAdvisor(source: .claude, target: .codex),
            enabledProviders: [.claude, .codex],
            connectionStates: [.claude: .connected, .codex: .connected],
            now: now)
        let expected = ContinuityFingerprint.make([session.id, ProviderID.codex.rawValue])
        XCTAssertEqual(result?.id, expected)
    }

    // MARK: - Helpers

    private func recentSession(provider: ProviderID, idParts: [String]) -> HandoffSessionSummary {
        HandoffSessionSummary(
            id: ContinuityFingerprint.make(idParts),
            provider: provider,
            projectName: "project",
            modifiedAt: now.addingTimeInterval(-60),
            hasUserText: true,
            hasAssistantText: true)
    }

    private func readyAdvisor(source: ProviderID, target: ProviderID) -> AdvisorSummary {
        var advisor = AdvisorSummary()
        advisor.readiness = [
            source: [.feature: .notReady],
            target: [.feature: .ready],
        ]
        advisor.ranked = [
            RankedProvider(provider: target, capacityHours: 7.8,
                           approximate: false, estimated: false),
        ]
        return advisor
    }

    private func makeForecast(
        state: ForecastState,
        emptyIn: TimeInterval?,
        leadTime: TimeInterval?
    ) -> UsageForecast {
        UsageForecast(
            label: "5h",
            usedPercent: 90,
            rate: 10,
            resetsAt: now.addingTimeInterval(3600),
            state: state,
            emptyIn: emptyIn,
            resetIn: 3600,
            sparePercent: nil,
            leadTime: leadTime,
            safeRate: 1)
    }
}
