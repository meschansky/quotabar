import XCTest
@testable import QuotaBar

/// "Can I finish this?" — simulated against measured rates only.
///
/// Most of what is asserted here is what the planner refuses to say: no
/// percentage without usable usage, no recommendation from an inferred quota,
/// no second reset assumed, no waiting suggested past a deadline.
final class TaskPlannerEngineTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_715_200)
    private let engine = TaskPlannerEngine()

    // MARK: - Builders

    private func snapshot(
        _ provider: ProviderID,
        _ windows: [(label: String, used: Double, resetIn: TimeInterval?,
                     approximate: Bool)],
        status: ProviderStatus = .ok
    ) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            windows: windows.map {
                UsageWindow(label: $0.label, usedPercent: $0.used,
                            resetsAt: $0.resetIn.map(now.addingTimeInterval),
                            approximate: $0.approximate)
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

    private func plan(_ request: TaskPlanRequest,
                      _ snapshots: [UsageSnapshot],
                      _ advisor: AdvisorSummary) -> TaskPlan {
        engine.plan(request, snapshots: snapshots, advisor: advisor, now: now)
    }

    private func result(_ plan: TaskPlan,
                        _ provider: ProviderID) -> ProviderTaskResult? {
        ([plan.recommended].compactMap { $0 } + plan.alternatives)
            .first { $0.provider == provider }
    }

    private var twoHours: TimeInterval { 2 * 3_600.0 }

    // MARK: - Validation

    func testADurationMustBePositive() {
        for duration in [TimeInterval(0), -60] {
            let errors = engine.validate(TaskPlanRequest(duration: duration),
                                         now: now, snapshots: [])
            XCTAssertTrue(errors.contains(.durationNotPositive), "\(duration)")
        }
    }

    func testADurationBeyondTwentyFourHoursIsRejectedAtTheBoundary() {
        let ok = engine.validate(
            TaskPlanRequest(duration: TaskPlanLimits.maximumDuration),
            now: now, snapshots: [snapshot(.codex, [("5h", 10, 3_600, false)])])
        XCTAssertFalse(ok.contains(.durationTooLong), "exactly 24h is allowed")

        let tooLong = engine.validate(
            TaskPlanRequest(duration: TaskPlanLimits.maximumDuration + 1),
            now: now, snapshots: [])
        XCTAssertTrue(tooLong.contains(.durationTooLong))
    }

    func testADeadlineInThePastIsRejected() {
        let errors = engine.validate(
            TaskPlanRequest(duration: twoHours,
                            deadline: now.addingTimeInterval(-60)),
            now: now, snapshots: [])
        XCTAssertTrue(errors.contains(.deadlineInPast))
    }

    /// Distinct from a past deadline: the deadline is in the future but lands
    /// before the scenario even begins.
    func testADeadlineBeforeACustomStartIsItsOwnError() {
        let errors = engine.validate(
            TaskPlanRequest(duration: twoHours,
                            deadline: now.addingTimeInterval(3_600),
                            start: .at(now.addingTimeInterval(7_200))),
            now: now, snapshots: [])
        XCTAssertTrue(errors.contains(.deadlineBeforeStart))
        XCTAssertFalse(errors.contains(.deadlineInPast))
    }

    func testParallelSessionsAreBoundedAtOneAndFour() {
        for sessions in [0, 5] {
            let errors = engine.validate(
                TaskPlanRequest(duration: twoHours, parallelSessions: sessions),
                now: now, snapshots: [])
            XCTAssertTrue(errors.contains(.parallelSessionsOutOfRange),
                          "\(sessions)")
        }
        for sessions in [1, 4] {
            let errors = engine.validate(
                TaskPlanRequest(duration: twoHours, parallelSessions: sessions),
                now: now,
                snapshots: [snapshot(.codex, [("5h", 10, 3_600, false)])])
            XCTAssertFalse(errors.contains(.parallelSessionsOutOfRange),
                           "\(sessions)")
        }
    }

    func testAStartBeyondTheHorizonIsRejected() {
        let errors = engine.validate(
            TaskPlanRequest(duration: twoHours,
                            start: .at(now.addingTimeInterval(
                                TaskPlanLimits.maximumStartOffset + 60))),
            now: now, snapshots: [])
        XCTAssertTrue(errors.contains(.startTooFarAhead))
    }

    func testNoUsableProviderIsAnError() {
        let errors = engine.validate(
            TaskPlanRequest(duration: twoHours), now: now,
            snapshots: [snapshot(.codex, [], status: .notConnected)])
        XCTAssertTrue(errors.contains(.noProvidersAvailable))
    }

    func testAnInvalidRequestPlansNothing() {
        let result = plan(TaskPlanRequest(duration: 0),
                          [snapshot(.codex, [("5h", 10, 3_600, false)])],
                          advisor([.codex: ["5h": 10]]))
        XCTAssertFalse(result.errors.isEmpty)
        XCTAssertNil(result.recommended)
        XCTAssertTrue(result.alternatives.isEmpty)
    }

    // MARK: - Fit

    func testAProviderThatFitsReportsItsRemainingCapacity() {
        let outcome = plan(TaskPlanRequest(duration: twoHours),
                           [snapshot(.codex, [("5h", 12, 5 * 3_600.0, false)])],
                           advisor([.codex: ["5h": 2]]))
        let codex = result(outcome, .codex)
        XCTAssertEqual(codex?.verdict, .fits)
        XCTAssertEqual(codex?.expectedRemainingPercent, 84)
        XCTAssertEqual(codex?.limitingWindowLabel, "5h")
        XCTAssertEqual(codex?.rateProvenance, .measured)
        XCTAssertEqual(codex?.expectedFinish, now.addingTimeInterval(twoHours))
        XCTAssertEqual(
            codex?.explanation,
            "Codex should finish this task with approximately 84% remaining.")
    }

    /// Exactly 15% left is not yet tight; the rule is "less than".
    func testFifteenPercentRemainingIsTheTightBoundaryAndIsNotTight() {
        let outcome = plan(TaskPlanRequest(duration: twoHours),
                           [snapshot(.codex, [("5h", 65, 5 * 3_600.0, false)])],
                           advisor([.codex: ["5h": 10]]))
        XCTAssertEqual(result(outcome, .codex)?.expectedRemainingPercent, 15)
        XCTAssertEqual(result(outcome, .codex)?.verdict, .fits)
    }

    func testJustUnderFifteenPercentRemainingIsTight() {
        let outcome = plan(TaskPlanRequest(duration: twoHours),
                           [snapshot(.codex, [("5h", 65.1, 5 * 3_600.0, false)])],
                           advisor([.codex: ["5h": 10]]))
        XCTAssertEqual(result(outcome, .codex)?.verdict, .tight)
    }

    /// The second tight rule: plenty of percent left, but almost no further
    /// working time at the pace being simulated.
    func testThirtyMinutesOfBufferIsTheBoundaryAndIsNotTight() {
        let outcome = plan(TaskPlanRequest(duration: 3_600),
                           [snapshot(.codex, [("5h", 40, 5 * 3_600.0, false)])],
                           advisor([.codex: ["5h": 40]]))
        let codex = result(outcome, .codex)
        XCTAssertEqual(codex?.expectedRemainingPercent, 20)
        XCTAssertEqual(codex?.bufferSeconds, 1_800)
        XCTAssertEqual(codex?.verdict, .fits)
    }

    func testJustUnderThirtyMinutesOfBufferIsTight() {
        let outcome = plan(TaskPlanRequest(duration: 3_600),
                           [snapshot(.codex, [("5h", 39, 5 * 3_600.0, false)])],
                           advisor([.codex: ["5h": 41]]))
        let codex = result(outcome, .codex)
        XCTAssertEqual(codex?.expectedRemainingPercent, 20)
        XCTAssertEqual(codex?.verdict, .tight)
    }

    func testAProviderThatRunsDryBeforeFinishingDoesNotFit() {
        let outcome = plan(TaskPlanRequest(duration: twoHours),
                           [snapshot(.claude, [("5h", 90, 5 * 3_600.0, false)])],
                           advisor([.claude: ["5h": 10]]))
        let claude = result(outcome, .claude)
        XCTAssertEqual(claude?.verdict, .doesNotFit)
        XCTAssertEqual(claude?.reason, .exhaustsBeforeFinish(shortfallSeconds: 3_600))
        XCTAssertEqual(
            claude?.explanation,
            "Claude is projected to run out about 1 hour before completion.")
    }

    // MARK: - Resets

    func testATaskCanFitBecauseAResetLandsSafelyPartWayThrough() {
        let outcome = plan(TaskPlanRequest(duration: twoHours),
                           [snapshot(.claude, [("5h", 50, 3_600, false)])],
                           advisor([.claude: ["5h": 20]]))
        let claude = result(outcome, .claude)
        XCTAssertEqual(claude?.verdict, .fits)
        XCTAssertTrue(claude?.crossesReset == true)
        XCTAssertEqual(claude?.expectedRemainingPercent, 80)
        XCTAssertTrue(outcome.assumptions.contains {
            $0.contains("reset") && $0.contains("Claude")
        })
    }

    func testExhaustingBeforeTheResetArrivesDoesNotFit() {
        let outcome = plan(TaskPlanRequest(duration: twoHours),
                           [snapshot(.claude, [("5h", 90, 3_600, false)])],
                           advisor([.claude: ["5h": 20]]))
        XCTAssertEqual(result(outcome, .claude)?.verdict, .doesNotFit)
        XCTAssertEqual(result(outcome, .claude)?.reason, .exhaustsBeforeReset)
    }

    /// One refill may be assumed because its time is known. A second may not.
    func testNoSecondResetIsEverAssumed() {
        let outcome = plan(TaskPlanRequest(duration: 3 * 3_600.0),
                           [snapshot(.claude, [("5h", 0, 3_600, false)])],
                           advisor([.claude: ["5h": 60]]))
        XCTAssertEqual(result(outcome, .claude)?.verdict, .doesNotFit)
    }

    // MARK: - Parallel sessions

    func testParallelSessionsMultiplyTheSimulatedRate() {
        let snapshots = [snapshot(.codex, [("5h", 10, 5 * 3_600.0, false)])]
        let rates = advisor([.codex: ["5h": 10]])
        let single = plan(TaskPlanRequest(duration: twoHours), snapshots, rates)
        let double = plan(TaskPlanRequest(duration: twoHours,
                                          parallelSessions: 2), snapshots, rates)
        XCTAssertEqual(result(single, .codex)?.expectedRemainingPercent, 70)
        XCTAssertEqual(result(double, .codex)?.expectedRemainingPercent, 50)
    }

    // MARK: - Evidence

    func testEveryWindowMustFit() {
        let outcome = plan(TaskPlanRequest(duration: twoHours),
                           [snapshot(.claude, [("5h", 10, 5 * 3_600.0, false),
                                               ("week", 95, 5 * 86_400.0, false)])],
                           advisor([.claude: ["5h": 2, "week": 10]]))
        XCTAssertEqual(result(outcome, .claude)?.verdict, .doesNotFit)
        XCTAssertEqual(result(outcome, .claude)?.limitingWindowLabel, "week")
    }

    /// A rate of zero would make capacity infinite under (100 − used) / rate.
    /// A provider that has never moved is unknown, not limitless.
    func testAZeroRateIsUnknownRatherThanInfiniteCapacity() {
        let outcome = plan(TaskPlanRequest(duration: twoHours),
                           [snapshot(.claude, [("5h", 10, 5 * 3_600.0, false),
                                               ("week", 20, 5 * 86_400.0, false)])],
                           advisor([.claude: ["5h": 10, "week": 0]]))
        let claude = result(outcome, .claude)
        XCTAssertEqual(claude?.verdict, .unknown)
        XCTAssertEqual(claude?.limitingWindowLabel, "week")
        XCTAssertEqual(claude?.reason, .rateNotMeasured)
    }

    func testAnUnmeasuredProviderBorrowsTheGeneralPaceAndSaysSo() {
        let outcome = plan(
            TaskPlanRequest(duration: twoHours),
            [snapshot(.codex, [("5h", 10, 5 * 3_600.0, false)]),
             snapshot(.grok, [("week", 10, 5 * 86_400.0, false)])],
            advisor([.codex: ["5h": 4], .grok: ["week": nil]]))
        XCTAssertEqual(result(outcome, .codex)?.rateProvenance, .measured)
        XCTAssertEqual(result(outcome, .grok)?.rateProvenance, .estimated)
        XCTAssertEqual(
            result(outcome, .grok)?.explanation,
            "Grok may fit, but its rate is estimated from your other providers.")
    }

    func testWithNoMeasuredRateAnywhereTheAnswerIsUnknown() {
        let outcome = plan(TaskPlanRequest(duration: twoHours),
                           [snapshot(.grok, [("week", 10, 5 * 86_400.0, false)])],
                           advisor([.grok: ["week": nil]], taskSizes: nil))
        XCTAssertEqual(result(outcome, .grok)?.verdict, .unknown)
        XCTAssertTrue(outcome.isLearning)
    }

    /// An inferred quota may be listed, but may never be the definitive answer.
    func testAnApproximateProviderIsNeverTheRecommendation() {
        let outcome = plan(TaskPlanRequest(duration: twoHours),
                           [snapshot(.gemini, [("~day", 5, 9 * 3_600.0, true)])],
                           advisor([.gemini: ["~day": 2]]))
        XCTAssertNil(outcome.recommended)
        let gemini = result(outcome, .gemini)
        XCTAssertEqual(gemini?.verdict, .fits)
        XCTAssertTrue(gemini?.quotaApproximate == true)
        XCTAssertEqual(
            gemini?.explanation,
            "Gemini's usage is inferred, so QuotaBar cannot confirm that this "
                + "task will fit.")
    }

    func testStaleDataIsDisclosed() {
        let outcome = plan(
            TaskPlanRequest(duration: twoHours),
            [snapshot(.codex, [("5h", 10, 5 * 3_600.0, false)], status: .stale)],
            advisor([.codex: ["5h": 2]]))
        XCTAssertTrue(result(outcome, .codex)?.isStale == true)
    }

    func testAProviderWithNoUsableUsageReportsNoPercentage() {
        let outcome = plan(
            TaskPlanRequest(duration: twoHours),
            [snapshot(.codex, [("5h", 10, 5 * 3_600.0, false)]),
             snapshot(.claude, [], status: .error)],
            advisor([.codex: ["5h": 2]]))
        let claude = result(outcome, .claude)
        XCTAssertEqual(claude?.verdict, .unknown)
        XCTAssertNil(claude?.expectedRemainingPercent, "never 0%")
        XCTAssertEqual(claude?.reason, .noUsableUsage)
    }

    func testAProviderAbsentFromTheSnapshotsIsNotPlannedFor() {
        let outcome = plan(TaskPlanRequest(duration: twoHours),
                           [snapshot(.codex, [("5h", 10, 5 * 3_600.0, false)])],
                           advisor([.codex: ["5h": 2]]))
        XCTAssertNil(result(outcome, .grok))
    }

    // MARK: - Deadline

    func testMissingTheDeadlineFailsWhateverTheQuotaSays() {
        let outcome = plan(
            TaskPlanRequest(duration: twoHours,
                            deadline: now.addingTimeInterval(3_600)),
            [snapshot(.codex, [("5h", 1, 5 * 3_600.0, false)])],
            advisor([.codex: ["5h": 1]]))
        let codex = result(outcome, .codex)
        XCTAssertEqual(codex?.verdict, .doesNotFit)
        XCTAssertEqual(codex?.reason, .missesDeadline(bySeconds: 3_600))
        XCTAssertEqual(codex?.explanation,
                       "Codex would finish about 1 hour after your deadline.")
    }

    // MARK: - Waiting

    func testWaitingForAResetIsSuggestedWhenItTurnsAMissIntoAFit() {
        let outcome = plan(TaskPlanRequest(duration: twoHours),
                           [snapshot(.claude, [("5h", 95, 3 * 3_600.0, false)])],
                           advisor([.claude: ["5h": 20]]))
        let claude = result(outcome, .claude)
        XCTAssertEqual(claude?.verdict, .doesNotFit)
        XCTAssertEqual(claude?.suggestedStart, now.addingTimeInterval(3 * 3_600.0))
        XCTAssertEqual(outcome.waitSuggestion?.provider, .claude)
    }

    func testWaitingIsNeverSuggestedWhenItWouldMissTheDeadline() {
        let outcome = plan(
            TaskPlanRequest(duration: twoHours,
                            deadline: now.addingTimeInterval(4 * 3_600.0)),
            [snapshot(.claude, [("5h", 95, 3 * 3_600.0, false)])],
            advisor([.claude: ["5h": 20]]))
        XCTAssertNil(result(outcome, .claude)?.suggestedStart)
        XCTAssertNil(outcome.waitSuggestion)
    }

    func testAResetBeyondTheHorizonIsNotOfferedAsAWait() {
        let outcome = plan(TaskPlanRequest(duration: twoHours),
                           [snapshot(.claude, [("week", 95, 5 * 86_400.0, false)])],
                           advisor([.claude: ["week": 20]]))
        XCTAssertNil(result(outcome, .claude)?.suggestedStart)
    }

    // MARK: - Ranking

    private var mixedField: ([UsageSnapshot], AdvisorSummary) {
        ([snapshot(.claude, [("5h", 80, 5 * 3_600.0, false)]),   // tight
         snapshot(.codex, [("5h", 10, 5 * 3_600.0, false)]),     // roomy fit
         snapshot(.grok, [("week", 10, 5 * 86_400.0, false)]),   // estimated fit
         snapshot(.gemini, [("~day", 5, 9 * 3_600.0, true)])],   // approximate
        advisor([.claude: ["5h": 6], .codex: ["5h": 2],
                 .grok: ["week": nil], .gemini: ["~day": 1]]))
    }

    func testRankingPutsTrustworthyFitsFirstAndInferredEvidenceLast() {
        let (snapshots, rates) = mixedField
        let outcome = plan(TaskPlanRequest(duration: twoHours), snapshots, rates)
        XCTAssertEqual(outcome.recommended?.provider, .codex)
        let order = ([outcome.recommended].compactMap { $0 }
                     + outcome.alternatives).map(\.provider)
        XCTAssertEqual(order, [.codex, .claude, .grok, .gemini])
    }

    func testTheFallbackIsTheNextUsableProviderAfterTheRecommendation() {
        let (snapshots, rates) = mixedField
        let outcome = plan(TaskPlanRequest(duration: twoHours), snapshots, rates)
        XCTAssertEqual(outcome.fallback?.provider, .claude)
    }

    func testWithinAClassMoreRemainingCapacityRanksHigher() {
        let outcome = plan(
            TaskPlanRequest(duration: twoHours),
            [snapshot(.claude, [("5h", 40, 5 * 3_600.0, false)]),
             snapshot(.codex, [("5h", 10, 5 * 3_600.0, false)])],
            advisor([.claude: ["5h": 2], .codex: ["5h": 2]]))
        XCTAssertEqual(outcome.recommended?.provider, .codex)
    }

    /// Both finish with exactly 50% left, but one answer depends on a reset
    /// arriving on time. The one that assumes less wins.
    func testFewerResetAssumptionsBreakATie() {
        let outcome = plan(
            TaskPlanRequest(duration: 3_600),
            [snapshot(.claude, [("5h", 40, 1_800, false)]),
             snapshot(.codex, [("5h", 30, 5 * 3_600.0, false)])],
            advisor([.claude: ["5h": 100], .codex: ["5h": 20]]))
        XCTAssertEqual(result(outcome, .claude)?.expectedRemainingPercent, 50)
        XCTAssertEqual(result(outcome, .codex)?.expectedRemainingPercent, 50)
        XCTAssertTrue(result(outcome, .claude)?.crossesReset == true)
        XCTAssertFalse(result(outcome, .codex)?.crossesReset == true)
        XCTAssertEqual(outcome.recommended?.provider, .codex)
    }

    /// An inferred quota is a bigger leap than a borrowed pace, so a measured
    /// quota ranks above it even though both are disclosed.
    func testAMeasuredQuotaOutranksAnInferredOneWithinTheSameClass() {
        let outcome = plan(
            TaskPlanRequest(duration: twoHours),
            [snapshot(.gemini, [("~day", 1, 9 * 3_600.0, true)]),
             snapshot(.grok, [("week", 10, 5 * 86_400.0, false)])],
            advisor([.gemini: ["~day": 1], .grok: ["week": nil]]))
        let order = ([outcome.recommended].compactMap { $0 }
                     + outcome.alternatives).map(\.provider)
        XCTAssertEqual(order, [.grok, .gemini])
        XCTAssertNil(outcome.recommended, "neither is definitive")
    }

    func testThePreferredProviderWinsAnOtherwiseExactTie() {
        let snapshots = [snapshot(.claude, [("5h", 10, 5 * 3_600.0, false)]),
                         snapshot(.codex, [("5h", 10, 5 * 3_600.0, false)])]
        let rates = advisor([.claude: ["5h": 2], .codex: ["5h": 2]])
        let neutral = plan(TaskPlanRequest(duration: twoHours), snapshots, rates)
        XCTAssertEqual(neutral.recommended?.provider, .claude,
                       "supplied order is the last tie-break")

        let preferred = plan(
            TaskPlanRequest(duration: twoHours, preferredProvider: .codex),
            snapshots, rates)
        XCTAssertEqual(preferred.recommended?.provider, .codex)
    }

    func testAPreferredProviderIsNotHonouredWhenItCannotFinish() {
        let outcome = plan(
            TaskPlanRequest(duration: twoHours, preferredProvider: .claude),
            [snapshot(.claude, [("5h", 95, 5 * 3_600.0, false)]),
             snapshot(.codex, [("5h", 10, 5 * 3_600.0, false)])],
            advisor([.claude: ["5h": 20], .codex: ["5h": 2]]))
        XCTAssertEqual(outcome.recommended?.provider, .codex)
    }

    func testAnUnavailablePreferredProviderIsIgnoredRatherThanBlocking() {
        let outcome = plan(
            TaskPlanRequest(duration: twoHours, preferredProvider: .grok),
            [snapshot(.codex, [("5h", 10, 5 * 3_600.0, false)])],
            advisor([.codex: ["5h": 2]]))
        XCTAssertTrue(outcome.errors.isEmpty)
        XCTAssertEqual(outcome.recommended?.provider, .codex)
        XCTAssertTrue(outcome.assumptions.contains { $0.contains("Grok") })
    }

    func testWhenNothingFitsThereIsNoRecommendation() {
        let outcome = plan(
            TaskPlanRequest(duration: twoHours),
            [snapshot(.claude, [("5h", 95, 5 * 3_600.0, false)]),
             snapshot(.codex, [("5h", 99, 5 * 3_600.0, false)])],
            advisor([.claude: ["5h": 20], .codex: ["5h": 20]]))
        XCTAssertNil(outcome.recommended)
        XCTAssertEqual(outcome.alternatives.count, 2)
    }

    // MARK: - Start times

    func testAfterNextResetStartsAtTheEarliestKnownReset() {
        let outcome = plan(
            TaskPlanRequest(duration: twoHours, start: .afterNextReset),
            [snapshot(.claude, [("5h", 95, 3 * 3_600.0, false)]),
             snapshot(.codex, [("5h", 50, 5 * 3_600.0, false)])],
            advisor([.claude: ["5h": 20], .codex: ["5h": 2]]))
        XCTAssertEqual(outcome.resolvedStart, now.addingTimeInterval(3 * 3_600.0))
        XCTAssertEqual(result(outcome, .claude)?.expectedFinish,
                       now.addingTimeInterval(5 * 3_600.0))
    }

    func testACustomStartShiftsTheWholeSimulation() {
        let outcome = plan(
            TaskPlanRequest(duration: twoHours,
                            start: .at(now.addingTimeInterval(3_600))),
            [snapshot(.codex, [("5h", 10, 5 * 3_600.0, false)])],
            advisor([.codex: ["5h": 2]]))
        XCTAssertEqual(outcome.resolvedStart, now.addingTimeInterval(3_600))
        XCTAssertEqual(result(outcome, .codex)?.expectedFinish,
                       now.addingTimeInterval(3 * 3_600.0))
    }

    // MARK: - Determinism and purity

    func testPlanningMutatesNothingAndRepeatsExactly() {
        let (snapshots, rates) = mixedField
        let request = TaskPlanRequest(duration: twoHours)
        let first = plan(request, snapshots, rates)
        let second = plan(request, snapshots, rates)
        XCTAssertEqual(first, second)

        let (snapshotsAfter, ratesAfter) = (snapshots, rates)
        XCTAssertEqual(snapshots, snapshotsAfter)
        XCTAssertEqual(rates, ratesAfter)
    }

    func testTheEvidenceNoteNamesWhatIsMeasuredAndWhatIsNot() throws {
        let (snapshots, rates) = mixedField
        let outcome = plan(TaskPlanRequest(duration: twoHours), snapshots, rates)
        let note = try XCTUnwrap(outcome.evidenceNote)
        XCTAssertTrue(note.contains("measured"), note)
        XCTAssertTrue(note.contains("Grok"), note)
    }

    /// The product promise: never a claim QuotaBar cannot support.
    func testNoExplanationEverOverclaims() {
        let (snapshots, rates) = mixedField
        let outcome = plan(TaskPlanRequest(duration: twoHours), snapshots, rates)
        let sentences = ([outcome.recommended].compactMap { $0 }
                         + outcome.alternatives).map(\.explanation)
            + outcome.assumptions + [outcome.evidenceNote ?? ""]
        for banned in ["guaranteed", "best model", "will definitely",
                       "optimal model", "smarter", "more capable"] {
            for sentence in sentences {
                XCTAssertFalse(sentence.lowercased().contains(banned),
                               "\"\(sentence)\" contains \"\(banned)\"")
            }
        }
    }
}
