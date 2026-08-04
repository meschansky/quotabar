import XCTest
@testable import QuotaBar

/// Everything the Planner screen says, derived without SwiftUI.
final class TaskPlannerPresentationTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_715_200)
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let english = Locale(identifier: "en_US_POSIX")

    private func snapshot(
        _ provider: ProviderID,
        _ windows: [(String, Double, TimeInterval?, Bool)],
        status: ProviderStatus = .ok
    ) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            windows: windows.map {
                UsageWindow(label: $0.0, usedPercent: $0.1,
                            resetsAt: $0.2.map(now.addingTimeInterval),
                            approximate: $0.3)
            },
            status: status, fetchedAt: now)
    }

    private func advisor(
        _ rates: [ProviderID: [String: Double?]],
        taskSizes: [TaskSize: Double]? = [.quickFix: 0.5, .feature: 2, .longRun: 8]
    ) -> AdvisorSummary {
        var summary = AdvisorSummary()
        summary.rates = rates
        summary.taskSizes = taskSizes
        return summary
    }

    private func present(_ plan: TaskPlan?,
                         _ advisor: AdvisorSummary) -> TaskPlannerPresentation {
        TaskPlannerPresentation(plan: plan, advisor: advisor, threshold: 85,
                                now: now, locale: english, timeZone: utc)
    }

    private func planned(_ request: TaskPlanRequest,
                         _ snapshots: [UsageSnapshot],
                         _ advisor: AdvisorSummary) -> TaskPlan {
        TaskPlannerEngine().plan(request, snapshots: snapshots,
                                 advisor: advisor, now: now)
    }

    // MARK: - Presets

    func testLearnedPresetsAreUsedAndMarkedAsLearned() {
        let presentation = present(nil, advisor([:]))
        XCTAssertTrue(presentation.presetsAreLearned)
        XCTAssertEqual(presentation.presets.map(\.label),
                       ["Quick fix", "Feature", "Long run"])
        XCTAssertEqual(presentation.presets.map(\.duration),
                       [1_800, 7_200, 28_800])
        XCTAssertNil(presentation.presetDisclosure)
    }

    /// The names survive, the numbers are disclosed as not yet learned.
    func testFallbackPresetsKeepTheirNamesAndSayTheyAreNotLearned() {
        let presentation = present(nil, advisor([:], taskSizes: nil))
        XCTAssertFalse(presentation.presetsAreLearned)
        XCTAssertEqual(presentation.presets.map(\.label),
                       ["Quick fix", "Feature", "Long run"])
        XCTAssertEqual(presentation.presets.map(\.duration),
                       [1_800, 7_200, 14_400])
        XCTAssertEqual(presentation.presetDisclosure,
                       "Typical durations, until QuotaBar has learned yours.")
    }

    // MARK: - States

    func testTheEmptyStateInvitesAnInputRatherThanShowingAVerdict() {
        let presentation = present(nil, advisor([:]))
        XCTAssertEqual(presentation.headline, "Plan a task")
        XCTAssertTrue(presentation.rows.isEmpty)
        XCTAssertNil(presentation.recommended)
    }

    func testTheLearningStateSaysWhatIsMissing() {
        let plan = planned(TaskPlanRequest(duration: 7_200),
                           [snapshot(.grok, [("week", 10, 5 * 86_400.0, false)])],
                           advisor([.grok: ["week": nil]], taskSizes: nil))
        let presentation = present(plan, advisor([:], taskSizes: nil))
        XCTAssertTrue(presentation.isLearning)
        XCTAssertEqual(presentation.headline,
                       "QuotaBar is still learning your working pace.")
    }

    func testWhenNothingFitsTheHeadlineSaysSoWithoutBlamingAProvider() {
        let plan = planned(
            TaskPlanRequest(duration: 7_200),
            [snapshot(.claude, [("5h", 95, 5 * 3_600.0, false)])],
            advisor([.claude: ["5h": 20]]))
        let presentation = present(plan, advisor([.claude: ["5h": 20]]))
        XCTAssertEqual(presentation.headline,
                       "No available provider is projected to finish this task.")
        XCTAssertNil(presentation.recommended)
        XCTAssertEqual(presentation.rows.count, 1)
    }

    func testEachValidationErrorBecomesOneReadableMessage() {
        let plan = planned(
            TaskPlanRequest(duration: 0, deadline: now.addingTimeInterval(-60),
                            parallelSessions: 9),
            [], advisor([:]))
        let presentation = present(plan, advisor([:]))
        XCTAssertEqual(Set(presentation.errorMessages), Set([
            "Enter how long the task will take.",
            "That deadline has already passed.",
            "Choose between 1 and 4 sessions.",
            "No provider is reporting usage right now.",
        ]))
        XCTAssertTrue(presentation.rows.isEmpty)
    }

    func testAnOverlongTaskIsItsOwnMessage() {
        let plan = planned(
            TaskPlanRequest(duration: TaskPlanLimits.maximumDuration + 60),
            [snapshot(.codex, [("5h", 12, 5 * 3_600.0, false)])],
            advisor([.codex: ["5h": 2]]))
        let presentation = present(plan, advisor([.codex: ["5h": 2]]))
        XCTAssertEqual(presentation.errorMessages,
                       ["QuotaBar plans up to 24 hours ahead."])
    }

    // MARK: - Recommendation

    private var field: ([UsageSnapshot], AdvisorSummary) {
        ([snapshot(.codex, [("5h", 12, 5 * 3_600.0, false)]),
          snapshot(.gemini, [("~day", 5, 9 * 3_600.0, true)])],
         advisor([.codex: ["5h": 2], .gemini: ["~day": 1]]))
    }

    func testTheRecommendationCarriesEveryFactTheCardShows() throws {
        let (snapshots, rates) = field
        let plan = planned(TaskPlanRequest(duration: 7_200), snapshots, rates)
        let presentation = present(plan, rates)
        let card = try XCTUnwrap(presentation.recommended)

        XCTAssertEqual(card.provider, .codex)
        XCTAssertEqual(card.verdictChip, "Fits")
        XCTAssertEqual(card.verdictTint, Palette.ok)
        XCTAssertEqual(card.finishText, "finishes 2:00")
        XCTAssertEqual(card.remainingText, "84% left")
        XCTAssertEqual(card.limitingText, "limited by the 5-hour window")
        XCTAssertEqual(presentation.headline, "Use Codex for this task")
    }

    func testAnInferredProviderIsListedWithItsDisclosureAndNeverRecommended() {
        let (snapshots, rates) = field
        let plan = planned(TaskPlanRequest(duration: 7_200), snapshots, rates)
        let presentation = present(plan, rates)
        let gemini = presentation.rows.first { $0.provider == .gemini }
        XCTAssertEqual(gemini?.disclosures, ["inferred quota"])
        XCTAssertNotEqual(presentation.recommended?.provider, .gemini)
    }

    /// Never "0% left" for a provider that could not be read.
    func testAProviderWithoutAReadingShowsAnEmDashNotZero() {
        let plan = planned(
            TaskPlanRequest(duration: 7_200),
            [snapshot(.codex, [("5h", 12, 5 * 3_600.0, false)]),
             snapshot(.claude, [], status: .error)],
            advisor([.codex: ["5h": 2]]))
        let presentation = present(plan, advisor([.codex: ["5h": 2]]))
        let claude = presentation.rows.first { $0.provider == .claude }
        XCTAssertEqual(claude?.remainingText, "—")
        XCTAssertEqual(claude?.verdictChip, "Unknown")
        XCTAssertNil(claude?.projectedPercent)
    }

    func testStaleAndEstimatedEvidenceAreBothDisclosed() {
        let plan = planned(
            TaskPlanRequest(duration: 7_200),
            [snapshot(.codex, [("5h", 12, 5 * 3_600.0, false)]),
             snapshot(.grok, [("week", 10, 5 * 86_400.0, false)], status: .stale)],
            advisor([.codex: ["5h": 2], .grok: ["week": nil]]))
        let presentation = present(plan, advisor([.codex: ["5h": 2]]))
        let grok = presentation.rows.first { $0.provider == .grok }
        XCTAssertEqual(grok?.disclosures, ["estimated pace", "stale reading"])
    }

    // MARK: - Waiting

    func testAResetOpportunityIsOfferedAsATimeNotAsAJudgement() {
        let plan = planned(
            TaskPlanRequest(duration: 7_200),
            [snapshot(.claude, [("5h", 95, 3 * 3_600.0, false)])],
            advisor([.claude: ["5h": 20]]))
        let presentation = present(plan, advisor([.claude: ["5h": 20]]))
        XCTAssertEqual(presentation.waitText, "Best after 3:00")
    }

    // MARK: - Accessibility

    func testARowReadsAsOneSentence() {
        let (snapshots, rates) = field
        let plan = planned(TaskPlanRequest(duration: 7_200), snapshots, rates)
        let presentation = present(plan, rates)
        let codex = presentation.rows.first { $0.provider == .codex }
        XCTAssertEqual(
            codex?.accessibilityLabel,
            "Codex, fits, 2 hours, finishes 2:00, about 84% remaining, "
                + "measured, limited by the 5-hour window.")
    }

    func testAnUnknownRowSaysThereIsNoProjection() {
        let plan = planned(
            TaskPlanRequest(duration: 7_200),
            [snapshot(.codex, [("5h", 12, 5 * 3_600.0, false)]),
             snapshot(.claude, [], status: .error)],
            advisor([.codex: ["5h": 2]]))
        let presentation = present(plan, advisor([.codex: ["5h": 2]]))
        let claude = presentation.rows.first { $0.provider == .claude }
        XCTAssertEqual(claude?.accessibilityLabel,
                       "Claude, unknown, 2 hours, no projection available.")
    }

    // MARK: - Honesty

    func testNothingThePlannerSaysOverclaims() {
        let (snapshots, rates) = field
        let plan = planned(TaskPlanRequest(duration: 7_200), snapshots, rates)
        let presentation = present(plan, rates)
        let text = [presentation.headline, presentation.subhead ?? "",
                    presentation.evidenceNote ?? "", presentation.waitText ?? ""]
            + presentation.rows.map(\.explanation)
            + presentation.rows.map(\.accessibilityLabel)
            + presentation.assumptions
        for banned in ["guaranteed", "best model", "will definitely",
                       "optimal", "smarter", "more capable"] {
            for sentence in text {
                XCTAssertFalse(sentence.lowercased().contains(banned),
                               "\"\(sentence)\" contains \"\(banned)\"")
            }
        }
    }
}
