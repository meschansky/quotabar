import XCTest
@testable import QuotaBar

final class ContinuityPresentationTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_840_000)

    func testOffStateCopy() {
        let p = ContinuityPresentation.make(
            state: .disabled, draft: nil, preview: nil, now: now)
        XCTAssertEqual(p.mode, .off)
        XCTAssertEqual(p.headline, "Continuity Mode is off")
        XCTAssertEqual(p.body, ContinuityPresentation.consentBody)
        XCTAssertTrue(p.body.contains("only after you enable this"))
        XCTAssertTrue(p.body.contains("never sent"))
        XCTAssertEqual(p.primaryButtonTitle, "Enable Continuity Mode")
    }

    func testNoSessionCopy() {
        let p = ContinuityPresentation.make(
            state: .noRecentSession, draft: nil, preview: nil, now: now)
        XCTAssertEqual(p.mode, .noRecentSession)
        XCTAssertEqual(p.body, ContinuityPresentation.noSessionBody)
    }

    func testAtRiskUsesCapacityCopyWithoutGuarantees() {
        let suggestion = ContinuitySuggestion(
            sessionID: "s", source: .claude, target: .codex,
            targetCapacityHours: 7.8, targetRateEstimated: false,
            reason: .cannotFitTypicalFeature)
        let session = HandoffSessionSummary(
            id: "s", provider: .claude, projectName: "p",
            modifiedAt: now.addingTimeInterval(-60),
            hasUserText: true, hasAssistantText: true)
        let p = ContinuityPresentation.make(
            state: .ready(sessions: [session], suggestion: suggestion),
            draft: nil, preview: nil, now: now)
        XCTAssertEqual(p.mode, .atRisk)
        XCTAssertTrue(p.headline.contains("may run out"))
        XCTAssertFalse(p.headline.contains("will run out"))
        XCTAssertTrue(p.body.contains("about 7.8 hours"))
        XCTAssertFalse(p.body.localizedCaseInsensitiveContains("best"))
    }

    func testEstimatedPaceDisclosure() {
        let suggestion = ContinuitySuggestion(
            sessionID: "s", source: .claude, target: .codex,
            targetCapacityHours: 5, targetRateEstimated: true,
            reason: .cannotFitTypicalFeature)
        let body = ContinuityPresentation.proactiveBody(for: suggestion)
        XCTAssertTrue(body.contains(ContinuityPresentation.estimatedPaceDisclosure))
    }

    func testPreviewRiskWarning() {
        let pack = HandoffPack(
            source: .claude, target: .codex,
            projectURL: URL(fileURLWithPath: "/tmp/p"),
            generatedAt: now,
            markdown: "# Continue",
            risks: [.possibleAPIKey],
            launchCommand: "cd -- '/tmp/p' && codex")
        let p = ContinuityPresentation.make(
            state: .ready(sessions: [], suggestion: nil),
            draft: HandoffDraft(objective: "o", previousState: "s", userNotes: ""),
            preview: pack, now: now)
        XCTAssertEqual(p.mode, .preview)
        XCTAssertEqual(p.riskWarning, ContinuityPresentation.riskReviewWarning)
    }

    func testRelativeTimeAndAccessibility() {
        let p = ContinuityPresentation.make(
            state: .scanning, draft: nil, preview: nil, now: now)
        XCTAssertFalse(p.accessibilitySummary.isEmpty)
        XCTAssertEqual(
            ContinuityPresentation.relativeTime(
                from: now.addingTimeInterval(-120), now: now),
            "2 min ago")
    }

    func testForecastHeadlineUsesAboutMinutes() {
        let suggestion = ContinuitySuggestion(
            sessionID: "s", source: .claude, target: .codex,
            targetCapacityHours: 7.8, targetRateEstimated: false,
            reason: .forecastRunningOut(emptyIn: 24 * 60, leadTime: nil))
        let headline = ContinuityPresentation.proactiveHeadline(for: suggestion)
        XCTAssertTrue(headline.contains("about 24 minutes"))
        XCTAssertFalse(headline.contains("will run out"))
    }
}
