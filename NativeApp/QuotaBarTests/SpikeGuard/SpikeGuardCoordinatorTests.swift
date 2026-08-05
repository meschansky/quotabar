import XCTest
@testable import QuotaBar

/// Records every aggregate write Spike Guard makes, so the privacy proof can
/// inspect the exact values persistence was handed rather than trusting that
/// the schema offers no column to carry them.
private actor RecordingSpikeStore: SpikeEventStoring {
    struct ActionRecord: Equatable, Sendable {
        let eventID: UUID
        let action: SpikeGuardUserAction
        let remindAt: Date?
    }

    private(set) var events: [PersistedSpikeEvent] = []
    private(set) var actions: [ActionRecord] = []
    private(set) var ended: [UUID] = []
    private(set) var clearCount = 0
    private(set) var readCount = 0
    private var open: [PersistedSpikeEvent]
    /// Makes the first `activeSpikeEvents()` throw, so restoration can be
    /// proven to survive a transient read failure.
    private var failNextRead: Bool

    init(open: [PersistedSpikeEvent] = [], failNextRead: Bool = false) {
        self.open = open
        self.failNextRead = failNextRead
    }

    private struct ReadFailure: Error {}

    /// Parks the next `upsertSpikeEvent` until released, so a test can land a
    /// user action in the middle of a refresh rather than hoping a `yield`
    /// happens to interleave.
    private var gate: CheckedContinuation<Void, Never>?
    private var holdNext = false
    private(set) var isHolding = false
    /// Parks the next `clearSpikeEvents` *after* the rows are gone, so a test
    /// can prove nothing still writes behind the DELETE.
    private var clearGate: CheckedContinuation<Void, Never>?
    private var holdClear = false
    private(set) var isHoldingClear = false
    /// Parks the next `activeSpikeEvents` *after* it has read, so a test can
    /// land a delete while restoration holds a pre-delete answer.
    private var readGate: CheckedContinuation<Void, Never>?
    private var holdRead = false
    private(set) var isHoldingRead = false

    func holdNextUpsert() { holdNext = true }

    func releaseUpsert() {
        isHolding = false
        gate?.resume()
        gate = nil
    }

    func holdNextClear() { holdClear = true }

    func releaseClear() {
        isHoldingClear = false
        clearGate?.resume()
        clearGate = nil
    }

    func holdNextRead() { holdRead = true }

    func releaseRead() {
        isHoldingRead = false
        readGate?.resume()
        readGate = nil
    }

    func upsertSpikeEvent(_ event: PersistedSpikeEvent) async throws {
        if holdNext {
            holdNext = false
            isHolding = true
            await withCheckedContinuation { gate = $0 }
        }
        events.append(event)
    }

    func activeSpikeEvents() async throws -> [PersistedSpikeEvent] {
        readCount += 1
        if failNextRead {
            failNextRead = false
            throw ReadFailure()
        }
        // Answered from the read, not from `open`: a delete landing while this
        // is parked is exactly the stale answer restoration must not trust.
        let answer = open
        if holdRead {
            holdRead = false
            isHoldingRead = true
            await withCheckedContinuation { readGate = $0 }
        }
        return answer
    }

    func setSpikeEventAction(eventID: UUID, action: SpikeGuardUserAction,
                             remindAt: Date?) async throws {
        actions.append(ActionRecord(eventID: eventID, action: action, remindAt: remindAt))
    }

    func endSpikeEvent(eventID: UUID, endedAt: Date) async throws {
        ended.append(eventID)
    }

    func clearSpikeEvents() async throws {
        clearCount += 1
        events.removeAll()
        open.removeAll()
        if holdClear {
            holdClear = false
            isHoldingClear = true
            await withCheckedContinuation { clearGate = $0 }
        }
    }

    /// Everything persistence has ever been handed, as one string.
    var everythingReceived: String {
        String(describing: events) + String(describing: actions)
            + String(describing: ended)
    }
}

/// The coordinator that turns Tasks 1–5 into a feature: consent, one shared
/// evidence batch, a per-window state machine, aggregate-only persistence, and
/// transient contributors that must never reach any of it.
@MainActor
final class SpikeGuardCoordinatorTests: XCTestCase {

    /// Deliberately not a whole second.
    ///
    /// A reset time reaches SQLite as a Double epoch, and `Date`'s conversion
    /// between its own reference date and the epoch is not bit-exact, so about
    /// half of all real instants come back from storage a fraction of a
    /// microsecond from the value that went in — unequal as values, identical
    /// as instants. A round-number fixture is always in the lucky half and
    /// would hide every place that matches a reset time exactly, so this suite
    /// deliberately runs on an instant from the unlucky half.
    private static let unroundedNow: Date = {
        let base = Date(timeIntervalSince1970: 1_785_715_200).timeIntervalSinceReferenceDate
        for step in 1...1_000 {
            let candidate = Date(timeIntervalSinceReferenceDate: base + Double(step) * 1e-7)
            let reset = candidate.addingTimeInterval(3_600)
            if Date(timeIntervalSince1970: reset.timeIntervalSince1970) != reset {
                return candidate
            }
        }
        return Date(timeIntervalSinceReferenceDate: base)
    }()

    private var now: Date { Self.unroundedNow }
    /// One hour of a five-hour window left, so every fixture sits in `.late`.
    private var reset: Date { now.addingTimeInterval(3_600) }
    private var key: SpikeWindowKey {
        SpikeWindowKey(provider: .claude, label: "5h", resetsAt: reset)
    }

    // MARK: - Fixtures

    private func settings(enabled: Bool = true) -> SettingsStore {
        let store = SettingsStore(defaults: UserDefaults(
            suiteName: "quotabar.spikeguard.\(UUID().uuidString)")!)
        store.spikeGuardEnabled = enabled
        store.replaceProviderSelection(enabled: [.claude, .codex], primary: .claude)
        return store
    }

    /// Four past days of ordinary late-phase burn: eight rate observations of
    /// 12% per hour each, spread across four distinct calendar days — one more
    /// than `SpikeGuardLimits` demands of a trustworthy baseline.
    private func baselineSamples(provider: ProviderID = .claude,
                                 days: Int = 4) -> [ActivitySample] {
        (1...days).flatMap { day -> [ActivitySample] in
            let anchor = now.addingTimeInterval(-Double(day) * 86_400)
            let dayReset = anchor.addingTimeInterval(3_000)
            return (0...2).map { step in
                ActivitySample(timestamp: anchor.addingTimeInterval(Double(step) * 600),
                               provider: provider, label: "5h",
                               usedPercent: 20 + Double(step) * 2, resetsAt: dayReset)
            }
        }
    }

    /// The in-progress burn: `impact` percent over the last ten minutes.
    private func currentSamples(provider: ProviderID = .claude,
                                impact: Double = 12) -> [ActivitySample] {
        [(-600.0, 50.0), (-300.0, 50 + impact / 2), (0.0, 50 + impact)].map {
            ActivitySample(timestamp: now.addingTimeInterval($0.0), provider: provider,
                           label: "5h", usedPercent: $0.1, resetsAt: reset)
        }
    }

    private func snapshot(_ provider: ProviderID = .claude, used: Double = 62,
                          label: String = "5h", resetsAt: Date? = nil,
                          approximate: Bool = false) -> UsageSnapshot {
        UsageSnapshot(provider: provider,
                      windows: [UsageWindow(label: label, usedPercent: used,
                                            resetsAt: resetsAt ?? reset,
                                            approximate: approximate)],
                      status: .ok, fetchedAt: now)
    }

    private func advisor(alternatives: [ProviderID] = [.codex]) -> AdvisorSummary {
        var value = AdvisorSummary()
        value.ranked = ([ProviderID.claude] + alternatives).map {
            RankedProvider(provider: $0, capacityHours: $0 == .claude ? 0.5 : 4,
                           approximate: false, estimated: false)
        }
        return value
    }

    private func session(_ name: String, at moment: Date, key: UInt64 = 1,
                         provider: ProviderID = .claude,
                         category: ActivityCategory = .buildEdit,
                         confidence: ActivityConfidence = .high)
        -> ActivitySessionEvidence {
        ActivitySessionEvidence(provider: provider, sessionKey: key, projectName: name,
                                lastActivityAt: moment, category: category,
                                confidence: confidence)
    }

    private func sessions(at moment: Date, projects: [String] = ["alpha"],
                          provider: ProviderID = .claude) -> [ActivitySessionEvidence] {
        projects.enumerated().map { index, name in
            session(name, at: moment, key: UInt64(index + 1), provider: provider)
        }
    }

    private func batch(_ sessions: [ActivitySessionEvidence] = [],
                       succeeded: Bool = true) -> ActivityEvidenceBatch {
        var value = ActivityEvidenceBatch()
        value.sessions = sessions
        value.succeeded = succeeded
        return value
    }

    private func coordinator(samples: [ActivitySample] = [],
                             settings: SettingsStore? = nil,
                             events: (any SpikeEventStoring)? = nil) async throws
        -> SpikeGuardCoordinator {
        let store = try HistoryStore(path: ":memory:")
        try await store.append(samples: samples)
        return SpikeGuardCoordinator(history: store,
                                     settings: settings ?? self.settings(),
                                     events: events)
    }

    @discardableResult
    private func refresh(_ coordinator: SpikeGuardCoordinator, at moment: Date,
                         snapshots: [UsageSnapshot]? = nil,
                         batches: [ProviderID: ActivityEvidenceBatch]? = nil,
                         summary: AdvisorSummary? = nil) async
        -> SpikeGuardAssessment? {
        await coordinator.refresh(
            snapshots: snapshots ?? [snapshot()],
            advisor: summary ?? advisor(),
            batches: batches ?? [.claude: batch(sessions(at: moment))],
            now: moment)
        return coordinator.assessment(provider: .claude, label: "5h")
    }

    // MARK: - Step 1 (brief, verbatim assertions)

    func testFailedEvidencePublishesUnavailableWithoutThrowing() async throws {
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples())

        let assessment = await refresh(coordinator, at: now,
                                       batches: [.claude: batch(succeeded: false)])

        XCTAssertEqual(assessment?.phase, .unavailable)
        XCTAssertTrue(coordinator.pendingNotifications.isEmpty)
        XCTAssertNil(coordinator.contributors[key])
    }

    /// THE privacy proof. A project name and a session key flow all the way
    /// through the coordinator's published memory, and nothing persistence was
    /// ever handed — events, actions, or endings — may contain either.
    func testStoredEventNeverReceivesContributorValues() async throws {
        let store = RecordingSpikeStore()
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(), events: store)
        let sentinelKey: UInt64 = 987_654_321_987
        let later = now.addingTimeInterval(301)

        await refresh(coordinator, at: now, batches: [.claude: batch([
            session("PRIVATE_PROJECT_SENTINEL", at: now, key: sentinelKey)])])
        await refresh(coordinator, at: later, batches: [.claude: batch([
            session("PRIVATE_PROJECT_SENTINEL", at: later, key: sentinelKey)])])
        await coordinator.perform(.remind, for: key, now: later)

        let events = await store.events
        XCTAssertFalse(events.isEmpty,
                       "the spike must really have been persisted, or this proves nothing")
        let received = await store.everythingReceived
        XCTAssertFalse(received.contains("PRIVATE_PROJECT"))
        XCTAssertFalse(received.contains("987654321987"))
        XCTAssertEqual(coordinator.contributors[key]?.first?.projectName,
                       "PRIVATE_PROJECT_SENTINEL",
                       "the sentinel really did travel through the coordinator")
    }

    // MARK: - Phases

    func testWarmingUpUntilThereIsEnoughPersonalHistory() async throws {
        let coordinator = try await coordinator(
            samples: baselineSamples(days: 1) + currentSamples())

        let assessment = await refresh(coordinator, at: now)

        XCTAssertEqual(assessment?.phase, .warmingUp)
        XCTAssertNil(assessment?.baselineMedianRate)
    }

    func testOrdinaryBurnPublishesNormalAndOpensNoEvent() async throws {
        let store = RecordingSpikeStore()
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(impact: 4), events: store)

        let assessment = await refresh(coordinator, at: now)

        XCTAssertEqual(assessment?.phase, .normal)
        let events = await store.events
        XCTAssertTrue(events.isEmpty, "an ordinary burn opens no event")
    }

    /// The premise the whole suite rests on, asserted rather than assumed: the
    /// fixture's reset time genuinely does not survive storage as an equal
    /// value, and the in-progress burn is measured anyway. Matching a stored
    /// reset time exactly would leave roughly half of all real windows
    /// permanently unmeasured — visible as a missing `observedRate`, never as
    /// an error.
    func testAWindowWhoseResetTimeDoesNotSurviveStorageIsStillMeasured() async throws {
        XCTAssertNotEqual(Date(timeIntervalSince1970: reset.timeIntervalSince1970), reset,
                          "this fixture must be one of the instants that does not round-trip")
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples())

        let assessment = await refresh(coordinator, at: now)

        XCTAssertNotNil(assessment?.observedRate)
        XCTAssertEqual(assessment?.phase, .watching)
        XCTAssertEqual(assessment?.baselineP90Rate ?? 0, 12, accuracy: 0.001,
                       "and the burn under judgement stayed out of its own baseline")
    }

    func testFirstAnomalousRefreshOnlyWatches() async throws {
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples())

        let assessment = await refresh(coordinator, at: now)

        XCTAssertEqual(assessment?.phase, .watching)
        XCTAssertTrue(coordinator.pendingNotifications.isEmpty)
        XCTAssertEqual(assessment?.consumedPercent ?? 0, 12, accuracy: 0.001)
        XCTAssertEqual(assessment?.multiplier ?? 0, 6, accuracy: 0.001)
    }

    func testSustainedSpikeBecomesActiveAndAsksToNotifyOnce() async throws {
        let store = RecordingSpikeStore()
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(), events: store)

        let first = await refresh(coordinator, at: now)
        XCTAssertEqual(first?.phase, .watching)

        let second = await refresh(coordinator, at: now.addingTimeInterval(301))
        XCTAssertEqual(second?.phase, .active)
        let request = try XCTUnwrap(coordinator.pendingNotifications[key])
        let eventID = request.eventID
        XCTAssertFalse(request.isReminder, "the first alert of an event is not a reminder")

        let third = await refresh(coordinator, at: now.addingTimeInterval(360))
        XCTAssertEqual(third?.phase, .active)
        XCTAssertTrue(coordinator.pendingNotifications.isEmpty,
                      "one event notifies once")

        let events = await store.events
        XCTAssertEqual(Set(events.map(\.eventID)), [eventID],
                       "every write belongs to the one open event")
    }

    /// A moved reset is a different window. Nothing carries over, and the event
    /// the old window left open is closed rather than leaked.
    func testMovedResetStartsANewWindowAndEndsTheOldEvent() async throws {
        let store = RecordingSpikeStore()
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(), events: store)
        await refresh(coordinator, at: now)
        let openedEvents = await store.events
        let opened = try XCTUnwrap(openedEvents.first?.eventID)

        let moved = reset.addingTimeInterval(5 * 3_600)
        let movedKey = SpikeWindowKey(provider: .claude, label: "5h", resetsAt: moved)
        let after = now.addingTimeInterval(301)
        await refresh(coordinator, at: after,
                      snapshots: [snapshot(resetsAt: moved)])

        XCTAssertNil(coordinator.assessments[key], "the old window is gone")
        // A window five hours out sits in `.early`, and the whole baseline is
        // `.late`, so the new window starts from nothing — not from the old
        // window's event.
        XCTAssertEqual(coordinator.assessments[movedKey]?.phase, .warmingUp)
        let ended = await store.ended
        XCTAssertEqual(ended, [opened])
    }

    /// On relaunch an already-notified event resumes rather than restarting,
    /// so nobody is told twice about the same spike.
    func testRestoredEventIsNotNotifiedAgainAfterRelaunch() async throws {
        let existing = PersistedSpikeEvent(
            eventID: UUID(), key: key, startedAt: now.addingTimeInterval(-900),
            lastSeenAt: now.addingTimeInterval(-60), endedAt: nil,
            observedRate: 72, baselineMedianRate: 12, baselineP90Rate: 12,
            multiplier: 6, consumedPercent: 12, phase: .active,
            userAction: .none, remindAt: nil)
        let store = RecordingSpikeStore(open: [existing])
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(), events: store)

        let assessment = await refresh(coordinator, at: now)

        XCTAssertEqual(assessment?.phase, .active)
        XCTAssertTrue(coordinator.pendingNotifications.isEmpty,
                      "an event that already notified must not notify again")
        let events = await store.events
        XCTAssertEqual(events.last?.eventID, existing.eventID)
        XCTAssertEqual(events.last?.startedAt, existing.startedAt)
        XCTAssertEqual(coordinator.contributors[key]?.count, 1,
                       "contributors are rebuilt from fresh evidence, never restored")
    }

    /// The event that is persisted must carry the TRACKER's state, not the
    /// assessment's. A notified event whose latest refresh could not be judged
    /// publishes `.unavailable`, and storing that phase makes the next launch
    /// restore it as never-notified — announcing the same spike twice.
    func testANotifiedEventSurvivingAnUnjudgeableRefreshDoesNotNotifyAgain()
        async throws {
        let store = RecordingSpikeStore()
        let first = try await coordinator(
            samples: baselineSamples() + currentSamples(), events: store)
        await refresh(first, at: now)
        await refresh(first, at: now.addingTimeInterval(301))
        XCTAssertFalse(first.pendingNotifications.isEmpty, "sanity: it notified once")

        // The last thing written before the process died: a failed batch.
        await refresh(first, at: now.addingTimeInterval(400),
                      batches: [.claude: batch(succeeded: false)])
        let written = await store.events
        let lastWritten = try XCTUnwrap(written.last)
        XCTAssertEqual(lastWritten.phase, .active,
                       "an unjudgeable refresh must not erase that the event fired")

        // Relaunch from exactly that row.
        let relaunched = RecordingSpikeStore(open: [lastWritten])
        let second = try await coordinator(
            samples: baselineSamples() + currentSamples(), events: relaunched)
        await refresh(second, at: now.addingTimeInterval(500))

        XCTAssertTrue(second.pendingNotifications.isEmpty,
                      "the restored event already notified")
    }

    /// A provider that reported nothing usable has not lost its window — a
    /// failed first poll returns an empty error row. Ending its open event
    /// there makes the spike announce itself again when the provider returns.
    func testAProviderThatReportedNothingKeepsItsOpenEvent() async throws {
        let store = RecordingSpikeStore()
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(), events: store)
        await refresh(coordinator, at: now)
        let opened = await store.events
        let eventID = try XCTUnwrap(opened.first?.eventID)

        // The next poll fails: an error row with no windows at all.
        let failed = UsageSnapshot(provider: .claude, windows: [], status: .error,
                                   fetchedAt: now.addingTimeInterval(150))
        await refresh(coordinator, at: now.addingTimeInterval(150),
                      snapshots: [failed])
        let ended = await store.ended
        XCTAssertTrue(ended.isEmpty, "a provider that went quiet has not lost its window")

        // And when it comes back, it is the same event that continues.
        let recovered = await refresh(coordinator, at: now.addingTimeInterval(301))
        XCTAssertEqual(recovered?.phase, .active)
        XCTAssertEqual(coordinator.pendingNotifications[key]?.eventID, eventID,
                       "the same event, notifying once — not a second one")
    }

    /// Two overlapping refreshes are reachable on the main actor: the usage
    /// observer against either consent toggle, each awaiting before it calls
    /// `refresh`. Both would read no tracker and open their own event, leaving
    /// the loser open in the table with nothing left to close it.
    func testOverlappingRefreshesOpenOneEventNotTwo() async throws {
        let store = RecordingSpikeStore()
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(), events: store)

        let snapshots = [snapshot()]
        let summary = advisor()
        let batches: [ProviderID: ActivityEvidenceBatch] =
            [.claude: batch(sessions(at: now))]
        let moment = now

        async let first: Void = coordinator.refresh(
            snapshots: snapshots, advisor: summary, batches: batches, now: moment)
        async let second: Void = coordinator.refresh(
            snapshots: snapshots, advisor: summary, batches: batches, now: moment)
        _ = await (first, second)

        let events = await store.events
        XCTAssertEqual(Set(events.map(\.eventID)).count, 1,
                       "one spike, one event")
    }

    /// A user action landing mid-refresh must survive the publish. Without the
    /// generation stamp, `trackers = nextTrackers` discards the suppression the
    /// user just chose and the alert computed before the tap is published — so
    /// they say "expected" and get alerted anyway.
    func testAnActionLandingMidRefreshSurvivesThePublish() async throws {
        let store = RecordingSpikeStore()
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(), events: store)
        await refresh(coordinator, at: now)

        let moment = now.addingTimeInterval(301)
        let snapshots = [snapshot()]
        let summary = advisor()
        let batches: [ProviderID: ActivityEvidenceBatch] =
            [.claude: batch(sessions(at: moment))]
        let answered = key

        // Park the refresh inside its own persist, so the tap genuinely lands
        // after `previous = trackers[key]` and before the publish.
        await store.holdNextUpsert()
        async let running: Void = coordinator.refresh(
            snapshots: snapshots, advisor: summary, batches: batches, now: moment)
        while await store.isHolding == false { await Task.yield() }
        await coordinator.perform(.expected, for: answered, now: moment)
        await store.releaseUpsert()
        await running

        XCTAssertTrue(coordinator.pendingNotifications.isEmpty,
                      "the user answered this spike before the alert was published")
        let later = await refresh(coordinator, at: now.addingTimeInterval(400))
        XCTAssertEqual(later?.phase, .active)
        XCTAssertTrue(coordinator.pendingNotifications.isEmpty,
                      "and the suppression is still there on the next refresh")
    }

    /// Opting out mid-refresh must stop the writing, not merely delete what was
    /// already there — a run that started before the opt-out would otherwise
    /// keep persisting rows after the user withdrew consent.
    func testDisablingMidRefreshLeavesNothingWrittenAfterwards() async throws {
        let store = RecordingSpikeStore()
        // Two spiking providers, so there is a second window still to persist
        // when the opt-out lands during the first one's write.
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples()
                + baselineSamples(provider: .codex) + currentSamples(provider: .codex),
            events: store)

        let snapshots = [snapshot(.claude), snapshot(.codex)]
        let summary = advisor()
        let batches: [ProviderID: ActivityEvidenceBatch] = [
            .claude: batch(sessions(at: now)),
            .codex: batch(sessions(at: now, provider: .codex)),
        ]
        let moment = now

        await store.holdNextUpsert()
        async let running: Void = coordinator.refresh(
            snapshots: snapshots, advisor: summary, batches: batches, now: moment)
        while await store.isHolding == false { await Task.yield() }
        await coordinator.disable()
        await store.releaseUpsert()
        await running

        // The parked write was already in flight and lands; nothing after the
        // opt-out may be written at all.
        let written = await store.events
        XCTAssertEqual(written.count, 1,
                       "only the write already in flight — the rest is after the opt-out")
        XCTAssertTrue(coordinator.assessments.isEmpty)
        XCTAssertTrue(coordinator.contributors.isEmpty)
        XCTAssertTrue(coordinator.pendingNotifications.isEmpty)
    }

    /// The delete has to be stamped before it is awaited, not after. A refresh
    /// suspended when the user taps Delete resumes *during* that await, and a
    /// stamp bumped afterwards lets it pass its own staleness check and write a
    /// row behind the DELETE — an event the user asked to be rid of, still in
    /// the table, with nothing anywhere to say so.
    func testARefreshResumingDuringTheDeleteWritesNothingBehindIt() async throws {
        let store = RecordingSpikeStore()
        // Two spiking providers, so there is a second window still to persist
        // when the refresh resumes into the middle of the delete.
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples()
                + baselineSamples(provider: .codex) + currentSamples(provider: .codex),
            events: store)

        let snapshots = [snapshot(.claude), snapshot(.codex)]
        let summary = advisor()
        let batches: [ProviderID: ActivityEvidenceBatch] = [
            .claude: batch(sessions(at: now)),
            .codex: batch(sessions(at: now, provider: .codex)),
        ]
        let moment = now

        await store.holdNextUpsert()
        async let running: Void = coordinator.refresh(
            snapshots: snapshots, advisor: summary, batches: batches, now: moment)
        while await store.isHolding == false { await Task.yield() }

        // The delete runs to completion and stays parked, so everything the
        // refresh does from here on happens after the rows were removed.
        await store.holdNextClear()
        async let clearing: Void = coordinator.clearHistory()
        while await store.isHoldingClear == false { await Task.yield() }
        await store.releaseUpsert()
        await running
        await store.releaseClear()
        await clearing

        let written = await store.events
        XCTAssertEqual(written.count, 1,
                       "only the write already in flight — the rest is behind the DELETE")
        XCTAssertEqual(written.map(\.key.provider), [.claude])
        XCTAssertTrue(coordinator.assessments.isEmpty)
    }

    /// Restoration reads the open events, then suspends. A delete landing in
    /// that gap must win: repopulating `trackers` from the pre-delete answer
    /// resurrects an event the user deleted, and the next refresh keeps writing
    /// it as though nothing had been asked.
    func testDeletingDuringRestorationIsNotUndoneByTheRestore() async throws {
        let existing = PersistedSpikeEvent(
            eventID: UUID(), key: key, startedAt: now.addingTimeInterval(-900),
            lastSeenAt: now.addingTimeInterval(-60), endedAt: nil,
            observedRate: 72, baselineMedianRate: 12, baselineP90Rate: 12,
            multiplier: 6, consumedPercent: 12, phase: .active,
            userAction: .none, remindAt: nil)
        let store = RecordingSpikeStore(open: [existing])
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(), events: store)

        let snapshots = [snapshot()]
        let summary = advisor()
        let batches: [ProviderID: ActivityEvidenceBatch] =
            [.claude: batch(sessions(at: now))]
        let moment = now

        await store.holdNextRead()
        async let running: Void = coordinator.refresh(
            snapshots: snapshots, advisor: summary, batches: batches, now: moment)
        while await store.isHoldingRead == false { await Task.yield() }
        await coordinator.disable()
        await store.releaseRead()
        await running

        XCTAssertTrue(coordinator.assessments.isEmpty)

        // The next refresh must start from nothing: a brand-new event, not the
        // deleted one carried forward by a restore that read it too early.
        await refresh(coordinator, at: now.addingTimeInterval(301))
        let written = await store.events
        XCTAssertFalse(written.contains { $0.eventID == existing.eventID },
                       "a deleted event may not come back through the restore")
        XCTAssertFalse(written.isEmpty, "the window is still watched, on its own new event")
    }

    /// The mid-refresh merge exists to keep the answer the user just gave. It
    /// must apply to the window they answered and to no other: every other
    /// tracker's `action`/`remindAt` is the pre-refresh value, and copying it
    /// back over the fresher one revives a reminder the run had just spent.
    func testAMidRefreshActionIsMergedOnlyIntoTheWindowItAnswered() async throws {
        let store = RecordingSpikeStore()
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples()
                + baselineSamples(provider: .codex) + currentSamples(provider: .codex),
            events: store)

        let snapshots = [snapshot(.claude), snapshot(.codex)]
        let summary = advisor()
        func batches(at moment: Date) -> [ProviderID: ActivityEvidenceBatch] {
            [.claude: batch(sessions(at: moment)),
             .codex: batch(sessions(at: moment, provider: .codex))]
        }
        func refresh(at moment: Date) async {
            await coordinator.refresh(snapshots: snapshots, advisor: summary,
                                      batches: batches(at: moment), now: moment)
        }
        let codexKey = SpikeWindowKey(provider: .codex, label: "5h", resetsAt: reset)

        // Both windows spike, both go active, and both are told to remind.
        await refresh(at: now)
        await refresh(at: now.addingTimeInterval(301))
        XCTAssertNotNil(coordinator.pendingNotifications[key])
        XCTAssertNotNil(coordinator.pendingNotifications[codexKey])
        await coordinator.perform(.remind, for: key, now: now.addingTimeInterval(301))
        await coordinator.perform(.remind, for: codexKey, now: now.addingTimeInterval(301))

        // Ten minutes on: both reminders come due and are spent. The user
        // answers Claude's while the refresh is parked in Claude's own write.
        let due = now.addingTimeInterval(950)
        let dueBatches = batches(at: due)
        let answered = key
        await store.holdNextUpsert()
        async let running: Void = coordinator.refresh(
            snapshots: snapshots, advisor: summary, batches: dueBatches, now: due)
        while await store.isHolding == false { await Task.yield() }
        await coordinator.perform(.expected, for: answered, now: due)
        await store.releaseUpsert()
        await running

        XCTAssertNil(coordinator.pendingNotifications[key],
                     "the window the user answered withdraws its alert")
        XCTAssertNotNil(coordinator.pendingNotifications[codexKey],
                        "the other window's reminder fired on this refresh")

        await refresh(at: now.addingTimeInterval(1_000))
        XCTAssertNil(coordinator.pendingNotifications[codexKey],
                     "a reminder fires once — answering Claude does not re-arm Codex")
    }

    /// One transient failure of the restore read must not forfeit restoration
    /// for the rest of the process.
    func testRestorationIsRetriedAfterAFailedRead() async throws {
        let existing = PersistedSpikeEvent(
            eventID: UUID(), key: key, startedAt: now.addingTimeInterval(-900),
            lastSeenAt: now.addingTimeInterval(-60), endedAt: nil,
            observedRate: 72, baselineMedianRate: 12, baselineP90Rate: 12,
            multiplier: 6, consumedPercent: 12, phase: .active,
            userAction: .none, remindAt: nil)
        let store = RecordingSpikeStore(open: [existing], failNextRead: true)
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(), events: store)

        // The refresh the read fails on judges nothing, so the window is still
        // free when the retry lands.
        await refresh(coordinator, at: now, batches: [.claude: batch(succeeded: false)])
        await refresh(coordinator, at: now.addingTimeInterval(60))

        let reads = await store.readCount
        XCTAssertEqual(reads, 2, "the failed read must be retried, not latched")
        let events = await store.events
        XCTAssertTrue(events.contains { $0.eventID == existing.eventID },
                      "the open event is picked up on the retry")
        XCTAssertTrue(coordinator.pendingNotifications.isEmpty,
                      "and it is still the already-notified event it was")
    }

    // MARK: - User actions

    func testExpectedSuppressesTheNotification() async throws {
        let store = RecordingSpikeStore()
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(), events: store)
        await refresh(coordinator, at: now)

        await coordinator.perform(.expected, for: key, now: now)
        let second = await refresh(coordinator, at: now.addingTimeInterval(301))

        XCTAssertEqual(second?.phase, .active)
        XCTAssertTrue(coordinator.pendingNotifications.isEmpty)
        let actions = await store.actions
        XCTAssertEqual(actions.map(\.action), [.expected])
        XCTAssertNil(actions.first?.remindAt)
    }

    func testSilenceUntilResetSuppressesTheNotification() async throws {
        let store = RecordingSpikeStore()
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(), events: store)
        await refresh(coordinator, at: now)

        await coordinator.perform(.silenceUntilReset, for: key, now: now)
        let second = await refresh(coordinator, at: now.addingTimeInterval(301))

        XCTAssertEqual(second?.phase, .active)
        XCTAssertTrue(coordinator.pendingNotifications.isEmpty)
        let actions = await store.actions
        XCTAssertEqual(actions.map(\.action), [.silenceUntilReset])
    }

    func testRemindSchedulesTenMinutesAndFiresOnce() async throws {
        let store = RecordingSpikeStore()
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(), events: store)
        await refresh(coordinator, at: now)
        await refresh(coordinator, at: now.addingTimeInterval(301))
        XCTAssertNotNil(coordinator.pendingNotifications[key])

        await coordinator.perform(.remind, for: key, now: now.addingTimeInterval(301))

        let actions = await store.actions
        XCTAssertEqual(actions.first?.remindAt, now.addingTimeInterval(901))
        XCTAssertTrue(coordinator.pendingNotifications.isEmpty,
                      "the action withdraws the alert it answered")

        await refresh(coordinator, at: now.addingTimeInterval(500))
        XCTAssertTrue(coordinator.pendingNotifications.isEmpty,
                      "the ten minutes are not up yet")

        await refresh(coordinator, at: now.addingTimeInterval(950))
        XCTAssertEqual(coordinator.pendingNotifications[key]?.isReminder, true,
                       "the second alert of an event carries its own identity")

        await refresh(coordinator, at: now.addingTimeInterval(1_000))
        XCTAssertTrue(coordinator.pendingNotifications.isEmpty,
                      "a reminder fires once, not every refresh after it")
    }

    // MARK: - Consent and deletion

    func testDisabledCoordinatorPublishesNothingAndPersistsNothing() async throws {
        let store = RecordingSpikeStore()
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(),
            settings: settings(enabled: false), events: store)

        let assessment = await refresh(coordinator, at: now)

        XCTAssertNil(assessment)
        XCTAssertTrue(coordinator.assessments.isEmpty)
        let events = await store.events
        XCTAssertTrue(events.isEmpty)
    }

    func testClearHistoryDeletesEventsWithoutRevokingConsent() async throws {
        let store = RecordingSpikeStore()
        let config = settings()
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(),
            settings: config, events: store)
        await refresh(coordinator, at: now)
        XCTAssertFalse(coordinator.assessments.isEmpty)

        await coordinator.clearHistory()

        let clears = await store.clearCount
        XCTAssertEqual(clears, 1)
        XCTAssertTrue(coordinator.assessments.isEmpty)
        XCTAssertTrue(coordinator.contributors.isEmpty)
        XCTAssertTrue(coordinator.pendingNotifications.isEmpty)
        XCTAssertTrue(config.spikeGuardEnabled,
                      "deleting the history is not an opt-out")
    }

    func testDisableDeletesEventsAndEveryPieceOfTransientState() async throws {
        let store = RecordingSpikeStore()
        let config = settings()
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples(),
            settings: config, events: store)
        await refresh(coordinator, at: now)
        let opened = await store.events
        let firstEventID = try XCTUnwrap(opened.first?.eventID)

        // Consent deliberately left ON, so every assertion below is `disable()`'s
        // work rather than the consent guard's.
        await coordinator.disable()

        let clears = await store.clearCount
        XCTAssertEqual(clears, 1)
        XCTAssertTrue(coordinator.assessments.isEmpty)
        XCTAssertTrue(coordinator.contributors.isEmpty)
        XCTAssertTrue(coordinator.pendingNotifications.isEmpty)
        XCTAssertTrue(config.spikeGuardEnabled, "the flag is AppEnvironment's to write")

        // The trackers went too: the next refresh starts a brand-new event
        // rather than continuing the one that was deleted.
        await refresh(coordinator, at: now.addingTimeInterval(301))
        let reopened = await store.events
        XCTAssertFalse(reopened.contains { $0.eventID == firstEventID },
                       "nothing from before the delete may come back")
    }

    // MARK: - Scope

    func testUnwatchedProvidersAndApproximateWindowsGetNoAssessment() async throws {
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples())
        let claude = UsageSnapshot(
            provider: .claude,
            windows: [UsageWindow(label: "5h", usedPercent: 62, resetsAt: reset,
                                  approximate: false),
                      UsageWindow(label: "~day", usedPercent: 30, resetsAt: reset,
                                  approximate: true)],
            status: .ok, fetchedAt: now)

        await coordinator.refresh(
            snapshots: [claude, snapshot(.grok), snapshot(.gemini)],
            advisor: advisor(),
            batches: [.claude: batch(sessions(at: now))], now: now)

        XCTAssertEqual(Set(coordinator.assessments.keys.map(\.provider)), [.claude])
        XCTAssertEqual(Set(coordinator.assessments.keys.map(\.label)), ["5h"])
    }

    func testOneFailedSourceOnlyMarksItsOwnProvider() async throws {
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples()
                + baselineSamples(provider: .codex) + currentSamples(provider: .codex))

        await coordinator.refresh(
            snapshots: [snapshot(.claude), snapshot(.codex)],
            advisor: advisor(),
            batches: [.claude: batch(succeeded: false),
                      .codex: batch(sessions(at: now, provider: .codex))],
            now: now)

        XCTAssertEqual(coordinator.assessment(provider: .claude, label: "5h")?.phase,
                       .unavailable)
        XCTAssertEqual(coordinator.assessment(provider: .codex, label: "5h")?.phase,
                       .watching)
    }

    func testNoAlternativeProviderIsRecommended() async throws {
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples())

        let alone = await refresh(coordinator, at: now,
                                  summary: advisor(alternatives: []))
        XCTAssertEqual(alone?.phase, .watching)
        XCTAssertNil(alone?.recommendation?.alternative)
        XCTAssertEqual(alone?.recommendation?.shouldReviewParallelWork, false)

        let busy = await refresh(
            coordinator, at: now.addingTimeInterval(301),
            batches: [.claude: batch(sessions(at: now.addingTimeInterval(301),
                                              projects: ["alpha", "beta"]))],
            summary: advisor(alternatives: []))
        XCTAssertEqual(busy?.recommendation?.shouldReviewParallelWork, true)
    }

    // MARK: - Contributors

    func testDominantCategoryAndContributorConfidenceComeFromLiveSessions() async throws {
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples())
        let live = [
            session("alpha", at: now, key: 1, category: .debugTest, confidence: .high),
            session("alpha", at: now.addingTimeInterval(-30), key: 2,
                    category: .debugTest, confidence: .medium),
            session("alpha", at: now.addingTimeInterval(-60), key: 3,
                    category: .debugTest, confidence: .high),
            session("beta", at: now.addingTimeInterval(-90), key: 4,
                    category: .buildEdit, confidence: .high),
        ]

        let assessment = await refresh(coordinator, at: now,
                                       batches: [.claude: batch(live)])

        XCTAssertEqual(assessment?.dominantCategory, .debugTest)
        XCTAssertEqual(assessment?.sessionCount, 4)
        XCTAssertEqual(assessment?.projectCount, 2)
        let rows = try XCTUnwrap(coordinator.contributors[key])
        XCTAssertEqual(rows.map(\.projectName), ["alpha", "beta"])
        XCTAssertEqual(rows.first?.sessionCount, 3)
        XCTAssertEqual(rows.first?.category, .debugTest)
        XCTAssertEqual(rows.first?.confidence, .medium,
                       "one medium session lowers the whole row")
        XCTAssertEqual(rows.first?.likelihood, .likelyMajor)
        XCTAssertEqual(rows.last?.likelihood, .possible)
    }

    func testContributorsAreRankedByRecencyThenCountThenNameAndCappedAtFive()
        async throws {
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples())
        let live = [
            session("alpha", at: now, key: 1),
            session("bravo", at: now.addingTimeInterval(-30), key: 2),
            session("charlie", at: now.addingTimeInterval(-60), key: 3),
            session("charlie", at: now.addingTimeInterval(-60), key: 4),
            session("delta", at: now.addingTimeInterval(-60), key: 5),
            session("echo", at: now.addingTimeInterval(-60), key: 6),
            session("foxtrot", at: now.addingTimeInterval(-90), key: 7),
            session("golf", at: now.addingTimeInterval(-120), key: 8),
        ]

        await refresh(coordinator, at: now, batches: [.claude: batch(live)])

        let rows = try XCTUnwrap(coordinator.contributors[key])
        XCTAssertEqual(rows.map(\.projectName),
                       ["alpha", "bravo", "charlie", "delta", "echo"],
                       "recency first, then session count, then name — capped at five")
        XCTAssertEqual(rows.count, 5)
    }

    /// A tie between two categories is broken by display order, not by whatever
    /// the dictionary happened to yield. Inverting the comparator must fail.
    func testDominantCategoryTieIsBrokenByDisplayOrder() async throws {
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples())
        let tied = [
            session("alpha", at: now, key: 1, category: .debugTest),
            session("alpha", at: now, key: 2, category: .debugTest),
            session("alpha", at: now, key: 3, category: .buildEdit),
            session("alpha", at: now, key: 4, category: .buildEdit),
        ]

        let assessment = await refresh(coordinator, at: now,
                                       batches: [.claude: batch(tied)])

        // buildEdit is index 0 of `ActivityCategory.displayOrder`, debugTest 1.
        XCTAssertEqual(assessment?.dominantCategory, .buildEdit)
        XCTAssertEqual(coordinator.contributors[key]?.first?.category, .buildEdit)
    }

    /// A scan that failed yields no contributors even if it collected some
    /// sessions before failing — a partial read is not evidence for naming a
    /// project, and the window reads `.unavailable` anyway.
    func testAFailedBatchCarryingSessionsStillNamesNoProject() async throws {
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples())

        let assessment = await refresh(
            coordinator, at: now,
            batches: [.claude: batch(sessions(at: now), succeeded: false)])

        XCTAssertEqual(assessment?.phase, .unavailable)
        XCTAssertEqual(assessment?.sessionCount, 0)
        XCTAssertEqual(assessment?.projectCount, 0)
        XCTAssertNil(coordinator.contributors[key])
    }

    /// Contributors answer "what is burning quota right now". An ordinary or
    /// still-warming window has no such question to answer.
    func testContributorsArePublishedOnlyWhileSomethingIsHappening() async throws {
        let quiet = try await coordinator(
            samples: baselineSamples() + currentSamples(impact: 4))
        let normal = await refresh(quiet, at: now)
        XCTAssertEqual(normal?.phase, .normal)
        XCTAssertNil(quiet.contributors[key], "an ordinary burn names no project")

        let spiking = try await coordinator(
            samples: baselineSamples() + currentSamples())
        let watching = await refresh(spiking, at: now)
        XCTAssertEqual(watching?.phase, .watching)
        XCTAssertNotNil(spiking.contributors[key])
    }

    /// A cooling event is still an event: the projects behind it are exactly
    /// what the user is looking at while it winds down.
    func testContributorsAreStillPublishedWhileAnEventCoolsDown() async throws {
        let store = try HistoryStore(path: ":memory:")
        try await store.append(samples: baselineSamples() + currentSamples())
        let coordinator = SpikeGuardCoordinator(history: store, settings: settings(),
                                                events: nil)
        await refresh(coordinator, at: now)
        await refresh(coordinator, at: now.addingTimeInterval(301))

        // A later, far gentler burn: 3% over fifteen minutes is 12%/h, below
        // the rearm threshold but still a measurable observation.
        try await store.append(samples: [
            ActivitySample(timestamp: now.addingTimeInterval(1_500), provider: .claude,
                           label: "5h", usedPercent: 62, resetsAt: reset),
            ActivitySample(timestamp: now.addingTimeInterval(1_950), provider: .claude,
                           label: "5h", usedPercent: 63.5, resetsAt: reset),
            ActivitySample(timestamp: now.addingTimeInterval(2_400), provider: .claude,
                           label: "5h", usedPercent: 65, resetsAt: reset),
        ])

        let cooling = await refresh(coordinator, at: now.addingTimeInterval(2_400))

        XCTAssertEqual(cooling?.phase, .cooldown)
        XCTAssertEqual(coordinator.contributors[key]?.count, 1,
                       "a cooling event still names its projects")
    }

    /// Two reset periods of one label can be live at once. The answer must be
    /// the current window, not whichever the dictionary yielded first.
    func testAssessmentPrefersTheNewestResetPeriodOfALabel() async throws {
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples())
        let older = reset
        let newer = reset.addingTimeInterval(5 * 3_600)
        let twoPeriods = UsageSnapshot(
            provider: .claude,
            windows: [UsageWindow(label: "5h", usedPercent: 62, resetsAt: older,
                                  approximate: false),
                      UsageWindow(label: "5h", usedPercent: 4, resetsAt: newer,
                                  approximate: false)],
            status: .ok, fetchedAt: now)

        await coordinator.refresh(snapshots: [twoPeriods], advisor: advisor(),
                                  batches: [.claude: batch(sessions(at: now))],
                                  now: now)

        XCTAssertEqual(coordinator.assessments.count, 2, "both windows are judged")
        XCTAssertEqual(coordinator.assessment(provider: .claude, label: "5h")?.key.resetsAt,
                       newer)
    }

    /// Stale evidence may still walk the phase all the way to `.active`, but it
    /// must never notify and must never claim a project.
    func testStaleEvidenceNeverNotifiesAndNamesNoProject() async throws {
        let coordinator = try await coordinator(
            samples: baselineSamples() + currentSamples())
        let stale: [ProviderID: ActivityEvidenceBatch] =
            [.claude: batch(sessions(at: now.addingTimeInterval(-3_600)))]

        await refresh(coordinator, at: now, batches: stale)
        let second = await refresh(coordinator, at: now.addingTimeInterval(301),
                                   batches: stale)

        XCTAssertEqual(second?.phase, .active)
        XCTAssertTrue(coordinator.pendingNotifications.isEmpty)
        XCTAssertNil(coordinator.contributors[key])
        XCTAssertEqual(second?.sessionCount, 0)
        XCTAssertEqual(second?.projectCount, 0)
    }
}
