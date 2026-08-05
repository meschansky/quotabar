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

    // MARK: - Relay copy

    func testEveryRelayStateHasCopyAndNoProgressClaim() {
        let states: [ContinuityRelayStatus] = [
            .awaitingPickup, .needsConfirmation, .active, .returnAvailable,
        ]
        for status in states {
            let cards = ContinuityPresentation.relayCards(
                [relay(status: status)], sessions: [], now: now)
            let card = try? XCTUnwrap(cards.first)
            XCTAssertEqual(cards.count, 1, "no card for \(status)")
            XCTAssertFalse(card?.headline.isEmpty ?? true)
            XCTAssertFalse(card?.detail.isEmpty ?? true)
            XCTAssertFalse(card?.accessibilityLabel.isEmpty ?? true)
            for forbidden in ["working on", "finished", "complete the", "%"] {
                XCTAssertFalse(
                    card?.headline.localizedCaseInsensitiveContains(forbidden) ?? false,
                    "\(status) headline claims progress: \(forbidden)")
            }
        }
    }

    func testAwaitingPickupSaysWhoItIsWaitingFor() {
        let card = ContinuityPresentation.relayCards(
            [relay(status: .awaitingPickup)], sessions: [], now: now).first
        XCTAssertEqual(card?.headline,
                       "Handoff copied to Codex · waiting for a matching session")
        XCTAssertEqual(card?.canPrepareReturn, false)
    }

    func testAmbiguityAsksInsteadOfNamingASession() {
        var receipt = relay(status: .needsConfirmation)
        receipt.candidateSessionIDs = ["x1", "x2"]
        let sessions = ["x1", "x2"].map {
            HandoffSessionSummary(
                id: $0, provider: .codex, projectName: "demo",
                modifiedAt: now.addingTimeInterval(-60),
                hasUserText: true, hasAssistantText: true,
                projectFingerprint: "fp")
        }
        let card = ContinuityPresentation.relayCards(
            [receipt], sessions: sessions, now: now).first
        XCTAssertEqual(card?.headline,
                       "We found multiple Codex sessions in this project")
        XCTAssertEqual(card?.candidates.map(\.id), ["x1", "x2"])
        XCTAssertEqual(card?.canPrepareReturn, false)
    }

    func testPickupSaysPickedUpAndDisclaimsCompletion() {
        var receipt = relay(status: .active)
        receipt.targetSessionID = "x1"
        receipt.pickedUpAt = now.addingTimeInterval(-8 * 60)
        receipt.lastActivityAt = now.addingTimeInterval(-60)
        let card = ContinuityPresentation.relayCards(
            [receipt], sessions: [], now: now).first
        XCTAssertEqual(card?.headline, "Codex picked up this project 8 min ago")
        XCTAssertTrue(card?.detail.contains("cannot tell whether the work is finished") == true)
        XCTAssertEqual(card?.canPrepareReturn, true)
    }

    func testReturnOffersTheOriginalProviderBack() {
        var receipt = relay(status: .returnAvailable)
        receipt.targetSessionID = "x1"
        receipt.lastActivityAt = now.addingTimeInterval(-60)
        let card = ContinuityPresentation.relayCards(
            [receipt], sessions: [], now: now).first
        XCTAssertEqual(card?.headline, "Prepare a return handoff to Claude")
        XCTAssertEqual(card?.canPrepareReturn, true)
    }

    func testCompletedRelaysLeaveTheActiveUI() {
        XCTAssertTrue(ContinuityPresentation.relayCards(
            [relay(status: .completed)], sessions: [], now: now).isEmpty)
    }

    func testRelayCardsReachThePresentation() {
        let p = ContinuityPresentation.make(
            state: .ready(sessions: [], suggestion: nil), draft: nil,
            preview: nil, now: now, relays: [relay(status: .awaitingPickup)])
        XCTAssertEqual(p.relayCards.count, 1)
    }

    private func relay(status: ContinuityRelayStatus) -> ContinuityRelayReceipt {
        ContinuityRelayReceipt(
            id: "relay-1", sourceProvider: .claude, targetProvider: .codex,
            sourceSessionID: "c1", projectFingerprint: "fp",
            createdAt: now.addingTimeInterval(-600), gitBaseline: nil,
            status: status)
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
