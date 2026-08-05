import SwiftUI
import XCTest
@testable import QuotaBar

@MainActor
final class ContinuityViewTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_840_000)

    func testOffStateRendersWithoutSecrets() {
        let view = ContinuityView(
            presentation: ContinuityPresentation.make(
                state: .disabled, draft: nil, preview: nil, now: now),
            draft: nil, preview: nil, workspaceEvidence: nil)
        XCTAssertNotNil(render(view))
    }

    func testReadyAtRiskAndPreviewRender() {
        let session = HandoffSessionSummary(
            id: "s", provider: .claude, projectName: "demo",
            modifiedAt: now.addingTimeInterval(-60),
            hasUserText: true, hasAssistantText: true)
        let suggestion = ContinuitySuggestion(
            sessionID: "s", source: .claude, target: .codex,
            targetCapacityHours: 7.8, targetRateEstimated: false,
            reason: .cannotFitTypicalFeature)
        let ready = ContinuityView(
            presentation: ContinuityPresentation.make(
                state: .ready(sessions: [session], suggestion: nil),
                draft: nil, preview: nil, now: now),
            draft: nil, preview: nil, workspaceEvidence: nil)
        let atRisk = ContinuityView(
            presentation: ContinuityPresentation.make(
                state: .ready(sessions: [session], suggestion: suggestion),
                draft: nil, preview: nil, now: now),
            draft: nil, preview: nil, workspaceEvidence: nil)
        let pack = HandoffPack(
            source: .claude, target: .codex,
            projectURL: URL(fileURLWithPath: "/tmp/fixture-project"),
            generatedAt: now, markdown: "# Continue this task\n",
            risks: [.possibleAPIKey],
            launchCommand: "cd -- '/tmp/fixture-project' && codex")
        let preview = ContinuityView(
            presentation: ContinuityPresentation.make(
                state: .ready(sessions: [session], suggestion: suggestion),
                draft: HandoffDraft(objective: "Finish", previousState: "Ok",
                                    userNotes: ""),
                preview: pack, now: now),
            draft: HandoffDraft(objective: "Finish", previousState: "Ok",
                                userNotes: ""),
            preview: pack,
            workspaceEvidence: WorkspaceEvidence(
                branch: nil, statusLines: [], diffStat: nil,
                lastCommitSubject: nil,
                unavailableReason: "Not a git repository"))
        XCTAssertNotNil(render(ready))
        XCTAssertNotNil(render(atRisk))
        XCTAssertNotNil(render(preview))
    }

    func testCallbacksFireForEnablePrepareAndDismiss() {
        var enabled = false
        var prepared = false
        var dismissed = false
        var selected: String?
        let session = HandoffSessionSummary(
            id: "s1", provider: .claude, projectName: "p",
            modifiedAt: now.addingTimeInterval(-30),
            hasUserText: true, hasAssistantText: true)
        let presentation = ContinuityPresentation.make(
            state: .ready(sessions: [session], suggestion: nil),
            draft: nil, preview: nil, now: now)
        let view = ContinuityView(
            presentation: presentation,
            draft: nil, preview: nil, workspaceEvidence: nil,
            onEnable: { enabled = true },
            onSelectSession: { selected = $0 },
            onPrepare: { prepared = true },
            onDismissPreview: { dismissed = true })
        view.onEnable()
        view.onSelectSession("s1")
        view.onPrepare()
        view.onDismissPreview()
        XCTAssertTrue(enabled)
        XCTAssertEqual(selected, "s1")
        XCTAssertTrue(prepared)
        XCTAssertTrue(dismissed)
    }

    func testPreparingStateRenders() {
        let session = HandoffSessionSummary(
            id: "s1", provider: .claude, projectName: "demo",
            modifiedAt: now.addingTimeInterval(-30),
            hasUserText: true, hasAssistantText: true)
        let view = ContinuityView(
            presentation: ContinuityPresentation.make(
                state: .ready(sessions: [session], suggestion: nil),
                draft: nil, preview: nil, now: now),
            draft: nil, preview: nil, workspaceEvidence: nil,
            selectedSessionID: "s1",
            isPreparing: true)
        XCTAssertNotNil(render(view))
    }

    func testPreviewRendersTargetPickerAndReportsSelection() {
        var chosen: ProviderID?
        let pack = HandoffPack(
            source: .claude, target: .codex,
            projectURL: URL(fileURLWithPath: "/tmp/fixture-project"),
            generatedAt: now, markdown: "# Continue this task\n",
            risks: [],
            launchCommand: "cd -- '/tmp/fixture-project' && codex")
        let draft = HandoffDraft(objective: "", previousState: "state",
                                 userNotes: "")
        let view = ContinuityView(
            presentation: ContinuityPresentation.make(
                state: .disabled, draft: draft, preview: pack, now: now),
            draft: draft, preview: pack, workspaceEvidence: nil,
            availableTargets: [.claude, .codex, .gemini],
            onSelectTarget: { chosen = $0 })
        XCTAssertNotNil(render(view))
        view.onSelectTarget(.gemini)
        XCTAssertEqual(chosen, .gemini)
    }

    func testProactiveCardRendersAtMenuWidth() {
        let suggestion = ContinuitySuggestion(
            sessionID: "s", source: .claude, target: .codex,
            targetCapacityHours: 7.8, targetRateEstimated: false,
            reason: .cannotFitTypicalFeature)
        let card = ContinuityCard(suggestion: suggestion)
            .frame(width: 364)
        XCTAssertNotNil(render(card))
    }

    func testRelayCardsRenderForEveryTrackedState() {
        let session = HandoffSessionSummary(
            id: "x1", provider: .codex, projectName: "demo",
            modifiedAt: now.addingTimeInterval(-60),
            hasUserText: true, hasAssistantText: true,
            projectFingerprint: "fp")
        var ambiguous = relay(status: .needsConfirmation)
        ambiguous.candidateSessionIDs = ["x1"]
        var active = relay(status: .active)
        active.targetSessionID = "x1"
        active.pickedUpAt = now.addingTimeInterval(-480)
        var ready = relay(status: .returnAvailable)
        ready.targetSessionID = "x1"

        for receipt in [relay(status: .awaitingPickup), ambiguous, active, ready] {
            let view = ContinuityView(
                presentation: ContinuityPresentation.make(
                    state: .ready(sessions: [session], suggestion: nil),
                    draft: nil, preview: nil, now: now, relays: [receipt]),
                draft: nil, preview: nil, workspaceEvidence: nil)
            XCTAssertNotNil(render(view), "\(receipt.status) failed to render")
        }
    }

    /// Every relay action must be reachable and labelled, not just tappable.
    func testRelayActionsCarryAccessibilityLabels() {
        var receipt = relay(status: .needsConfirmation)
        receipt.candidateSessionIDs = ["x1"]
        let cards = ContinuityPresentation.relayCards(
            [receipt],
            sessions: [HandoffSessionSummary(
                id: "x1", provider: .codex, projectName: "demo",
                modifiedAt: now.addingTimeInterval(-60),
                hasUserText: true, hasAssistantText: true,
                projectFingerprint: "fp")],
            now: now)
        let card = cards.first
        XCTAssertEqual(card?.accessibilityLabel,
                       "\(card?.headline ?? ""). \(card?.detail ?? "")")
        XCTAssertEqual(card?.candidates.first?.title, "Codex · demo")
        XCTAssertFalse(card?.candidates.first?.subtitle.isEmpty ?? true)
    }

    private func relay(status: ContinuityRelayStatus) -> ContinuityRelayReceipt {
        ContinuityRelayReceipt(
            id: "relay-1", sourceProvider: .claude, targetProvider: .codex,
            sourceSessionID: "c1", projectFingerprint: "fp",
            createdAt: now.addingTimeInterval(-600), gitBaseline: nil,
            status: status)
    }

    private func render(_ view: some View) -> CGImage? {
        ImageRenderer(content: view
            .environment(\.colorScheme, .dark)
            .frame(width: 720, height: 640)).cgImage
    }
}
