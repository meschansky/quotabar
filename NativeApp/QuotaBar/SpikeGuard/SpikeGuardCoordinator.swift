import Foundation

/// One project that may be contributing to a live spike.
///
/// TRANSIENT, IN-MEMORY ONLY. Built from `ActivityEvidenceBatch.sessions` and
/// published for the running process to draw; never persisted, logged,
/// exported, put in a notification body, or copied to the clipboard. Nothing
/// here carries a percentage: a project is "likely" or "possible", never a
/// number, because the evidence cannot support one.
struct SpikeContributor: Identifiable, Equatable, Sendable {
    enum Likelihood: String, Sendable {
        case likelyMajor = "likely major contributor"
        case possible = "possible contributor"
    }

    let id: String
    let projectName: String
    let sessionCount: Int
    let lastActivityAt: Date
    let category: ActivityCategory
    let confidence: ActivityConfidence
    let likelihood: Likelihood
}

/// One window's request for exactly one notification.
///
/// `isReminder` exists for the notification identifier alone: a reminder
/// carries its own ID so it arrives as a new alert rather than silently
/// replacing the one it is reminding the user about. Nothing here is a
/// contributor, a project, or a category — the notification body is built from
/// aggregates only.
struct SpikeAlertRequest: Equatable, Sendable {
    let eventID: UUID
    let isReminder: Bool
}

/// The aggregate-only persistence Spike Guard is allowed to reach.
///
/// It exists as a protocol for one reason: a test can substitute a recorder and
/// prove that no project name or session key was ever handed to persistence —
/// a claim about the *values* written, which inspecting the schema cannot make.
/// `HistoryStore` is the only production conformer, and its `spike_events`
/// table has no column that could hold one anyway.
protocol SpikeEventStoring: Sendable {
    func upsertSpikeEvent(_ event: PersistedSpikeEvent) async throws
    func activeSpikeEvents() async throws -> [PersistedSpikeEvent]
    func setSpikeEventAction(eventID: UUID, action: SpikeGuardUserAction,
                             remindAt: Date?) async throws
    func endSpikeEvent(eventID: UUID, endedAt: Date) async throws
    func clearSpikeEvents() async throws
}

extension HistoryStore: SpikeEventStoring {}

/// Turns the shared evidence scan and recorded usage history into one guard
/// state per window: is this burn abnormal for *this* user, has it sustained,
/// and which live projects might be behind it.
///
/// It scans nothing. `LocalActivityEvidenceCoordinator` owns the sources and
/// hands the same batches to every consumer, because the sources are
/// incremental readers and a second scan would find the records already
/// consumed.
///
/// Two kinds of state live here and must never mix. Aggregate numbers —
/// rates, multipliers, phases, the user's answer — round-trip through
/// `spike_events`. Project names, session counts and categories exist only in
/// `contributors`, in memory, for as long as the batch that carried them is
/// current. Building a contributor makes no call into persistence at all.
///
/// Every path is failure-isolated: a history read that throws, a batch that
/// failed, or a window with no baseline yet marks only that one window, and
/// `refresh` never throws.
@MainActor
final class SpikeGuardCoordinator: ObservableObject {

    /// The most projects a spike will ever name. Beyond a handful the list
    /// stops being a lead and starts being a directory listing.
    static let maximumContributors = 5
    /// How long "remind me" waits before the one repeat it permits.
    static let reminderDelay: TimeInterval = 10 * 60
    /// Claude and Codex only — the providers whose local evidence QuotaBar can
    /// read at all. Everything else is out of scope, not merely quiet.
    private static let watchedProviders: Set<ProviderID> = [.claude, .codex]

    @Published private(set) var assessments: [SpikeWindowKey: SpikeGuardAssessment] = [:]
    @Published private(set) var contributors: [SpikeWindowKey: [SpikeContributor]] = [:]
    /// Windows whose latest refresh asked for a notification, and the event
    /// each alert belongs to. Rebuilt every refresh, so an alert that is not
    /// delivered immediately is not delivered late.
    @Published private(set) var pendingNotifications: [SpikeWindowKey: SpikeAlertRequest] = [:]

    private let history: HistoryStore
    private let events: any SpikeEventStoring
    private let settings: SettingsStore
    private let baselines = SpikeGuardBaselineEngine()
    private let engine = SpikeGuardEngine()
    private var trackers: [SpikeWindowKey: SpikeGuardTracker] = [:]
    private var hasRestored = false
    private var isRefreshing = false
    /// Bumped by anything that mutates `trackers` or `pendingNotifications`
    /// from outside a refresh. A refresh captures it at the top and checks it
    /// again before publishing, because everything in between can suspend.
    private var generation = 0
    /// The generation at which state was last wiped. A refresh that started
    /// before a wipe must publish nothing and persist nothing.
    private var clearedAt = 0
    /// Windows the user answered since the running refresh began — the only
    /// ones whose pre-refresh `action`/`remindAt` may survive its publish.
    /// Cleared at the top of every refresh.
    private var answeredDuringRefresh: Set<SpikeWindowKey> = []

    init(history: HistoryStore, settings: SettingsStore,
         events: (any SpikeEventStoring)? = nil) {
        self.history = history
        self.settings = settings
        // Defaulted to the same store; the seam exists for the privacy proof.
        self.events = events ?? history
    }

    /// The newest reset period wins, so the answer never depends on dictionary
    /// ordering if two reset periods of one label are briefly both present.
    func assessment(provider: ProviderID, label: String) -> SpikeGuardAssessment? {
        assessments
            .filter { $0.key.provider == provider && $0.key.label == label }
            .max { ($0.key.resetsAt ?? .distantPast) < ($1.key.resetsAt ?? .distantPast) }?
            .value
    }

    /// The one window worth showing for a provider, with the key it belongs to.
    ///
    /// A provider can have two windows judged at once — a five-hour and a weekly
    /// — so the card picks the liveliest, newest one, and every action the card
    /// offers is applied to exactly that key. Deriving it here rather than in
    /// SwiftUI is what stops the card and the button from meaning two different
    /// windows.
    func focus(provider: ProviderID)
        -> (key: SpikeWindowKey, assessment: SpikeGuardAssessment)? {
        assessments
            .filter { $0.key.provider == provider }
            .max {
                (Self.urgency($0.value.phase), $0.key.resetsAt ?? .distantPast)
                    < (Self.urgency($1.value.phase), $1.key.resetsAt ?? .distantPast)
            }
            .map { (key: $0.key, assessment: $0.value) }
    }

    private static func urgency(_ phase: SpikeGuardPhase) -> Int {
        switch phase {
        case .active: 5
        case .cooldown: 4
        case .watching: 3
        case .warmingUp: 2
        case .unavailable: 1
        case .normal, .disabled: 0
        }
    }

    // MARK: - Refresh

    /// Re-evaluates every watched window against the batches one shared scan
    /// produced. Never throws: a failure marks its own window and stops there.
    func refresh(snapshots: [UsageSnapshot], advisor: AdvisorSummary,
                 batches: [ProviderID: ActivityEvidenceBatch], now: Date) async {
        guard settings.spikeGuardEnabled else {
            clearPublishedState()
            return
        }
        // This method reads `trackers`, suspends on history and the event
        // store, then overwrites `trackers` and `pendingNotifications`
        // wholesale. Two things can interleave with that, and they need
        // different answers.
        //
        // Another `refresh` is simply dropped. It would evaluate the same
        // windows from equally fresh evidence, so the only cost is one cycle
        // of contributors; letting it through would open a second event for
        // one spike. Nothing suspends between this check and the flag, so the
        // guard genuinely serializes refresh against refresh.
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        // `perform` and `disable` are NOT serialized by that flag — they are
        // user actions and must not wait on a refresh. They are covered by the
        // generation stamp checked at the publish below instead.
        let stamp = generation
        answeredDuringRefresh.removeAll()

        await restoreOpenEventsIfNeeded(matching: liveKeys(in: snapshots), stamp: stamp)

        let enabled = settings.enabledProviderIDs
        var nextAssessments: [SpikeWindowKey: SpikeGuardAssessment] = [:]
        var nextContributors: [SpikeWindowKey: [SpikeContributor]] = [:]
        var nextPending: [SpikeWindowKey: SpikeAlertRequest] = [:]
        var nextTrackers: [SpikeWindowKey: SpikeGuardTracker] = [:]

        var refreshed: Set<ProviderID> = []

        for snapshot in snapshots where snapshot.hasUsableUsage {
            guard Self.watchedProviders.contains(snapshot.provider) else { continue }
            refreshed.insert(snapshot.provider)
            let batch = batches[snapshot.provider]
            let live = liveSessions(batch, now: now)
            let rows = contributorRows(live)

            for window in snapshot.windows where !window.approximate {
                let key = SpikeWindowKey(provider: snapshot.provider, label: window.label,
                                         resetsAt: window.resetsAt)
                let previous = trackers[key]
                let evaluation = await evaluate(key: key, window: window, batch: batch,
                                                live: live, advisor: advisor,
                                                enabled: enabled, tracker: previous, now: now)

                nextAssessments[key] = evaluation.assessment
                if !rows.isEmpty, Self.showsContributors(evaluation.assessment.phase) {
                    nextContributors[key] = rows
                }
                nextTrackers[key] = evaluation.tracker
                if evaluation.shouldNotify, let eventID = evaluation.tracker?.eventID {
                    // The only way the engine notifies twice for one event is
                    // the reminder the user asked for, so an event that had
                    // already fired identifies this alert as that reminder.
                    nextPending[key] = SpikeAlertRequest(
                        eventID: eventID,
                        isReminder: previous?.didNotify == true
                            && previous?.eventID == eventID)
                }
                await persist(evaluation, key: key, previous: previous, now: now,
                              stamp: stamp)
            }
        }

        // A window that vanished from a provider that DID report — a moved
        // reset — takes any event it had open with it, rather than leaving one
        // open in the table for the retention period. A provider that reported
        // nothing usable this refresh is a different thing entirely: a failed
        // first poll returns an empty error row, and ending its event there
        // would make the spike announce itself a second time once the provider
        // came back. Those trackers are carried, not swept.
        for (key, tracker) in trackers where nextTrackers[key] == nil {
            guard refreshed.contains(key.provider) else {
                nextTrackers[key] = tracker
                continue
            }
            if let eventID = tracker.eventID {
                try? await events.endSpikeEvent(eventID: eventID, endedAt: now)
            }
        }

        // Consent revoked, or the state wiped, while this run was suspended:
        // publish nothing. Everything here was computed for a feature the user
        // has since switched off, and republishing it would undo the opt-out.
        guard !isStale(since: stamp) else { return }

        // A user action landed mid-run. Discarding the whole refresh would
        // lose the event it just opened — a later refresh cannot re-derive an
        // event ID or a `watchingSince`, and restoration has already latched —
        // so merge instead, and merge only the two fields `perform` owns.
        // Everything else in a tracker was computed by this run and is the
        // fresher value.
        //
        // Only the windows actually answered, and only while they are still
        // the same event. Every other tracker in `trackers` holds this run's
        // stale input, so copying from it would revive an action or a reminder
        // time the run had just spent or cleared — the user would answer one
        // window and silence another.
        for key in answeredDuringRefresh {
            guard let current = trackers[key], nextTrackers[key] != nil,
                  nextTrackers[key]?.eventID == current.eventID else { continue }
            nextTrackers[key]?.action = current.action
            nextTrackers[key]?.remindAt = current.remindAt
            // The user just answered this spike; do not then alert them.
            if current.action != .none { nextPending[key] = nil }
        }

        trackers = nextTrackers
        assessments = nextAssessments
        contributors = nextContributors
        pendingNotifications = nextPending
    }

    /// Whether work started at `stamp` has been overtaken by an opt-out or a
    /// delete, and must neither publish nor persist.
    private func isStale(since stamp: Int) -> Bool {
        !settings.spikeGuardEnabled || clearedAt > stamp
    }

    /// Records the user's answer to one event: aggregate action and reminder
    /// time only. It also withdraws any alert still pending for that window —
    /// answering a spike must not be followed by being told about it.
    func perform(_ action: SpikeGuardUserAction, for key: SpikeWindowKey,
                 now: Date) async {
        generation += 1
        guard var tracker = trackers[key] else { return }
        answeredDuringRefresh.insert(key)
        tracker.action = action
        tracker.remindAt = action == .remind
            ? now.addingTimeInterval(Self.reminderDelay) : nil
        trackers[key] = tracker
        pendingNotifications[key] = nil
        guard let eventID = tracker.eventID else { return }
        try? await events.setSpikeEventAction(eventID: eventID, action: action,
                                              remindAt: tracker.remindAt)
    }

    /// The user-facing delete action. Usable while the feature is on, so
    /// someone can clear the record without also opting out.
    ///
    /// The wipe is stamped *before* the delete is awaited. A refresh suspended
    /// at the moment the user taps Delete resumes during that await, and a
    /// stamp bumped afterwards would let it pass its own staleness check and
    /// write a row behind the DELETE. The one write already inside the store
    /// when the delete begins is not preventable from here and does land.
    func clearHistory() async {
        clearPublishedState()
        try? await events.clearSpikeEvents()
    }

    /// The opt-out. Identical work: with consent withdrawn there is nothing
    /// left to keep, and Activity Breakdown's own aggregates are none of this
    /// coordinator's business.
    func disable() async {
        await clearHistory()
    }

    // MARK: - Evaluation

    private func evaluate(key: SpikeWindowKey, window: UsageWindow,
                          batch: ActivityEvidenceBatch?, live: [ActivitySessionEvidence],
                          advisor: AdvisorSummary, enabled: Set<ProviderID>,
                          tracker: SpikeGuardTracker?, now: Date) async
        -> SpikeGuardEvaluation {
        let recommendation = SpikeGuardEngine.recommendation(
            spiking: key.provider, ranked: advisor.ranked,
            sessionCount: live.count, enabled: enabled)

        func input(baseline: SpikeBaseline?, observation: SpikeObservation?,
                   succeeded: Bool) -> SpikeGuardEvaluationInput {
            SpikeGuardEvaluationInput(
                key: key, window: window, baseline: baseline, observation: observation,
                evidenceSucceeded: succeeded, evidenceIsFresh: !live.isEmpty,
                sessionCount: live.count,
                projectCount: Set(live.map(\.projectName)).count,
                dominantCategory: dominantCategory(live),
                recommendation: recommendation, now: now)
        }

        // A failed batch and a history read that could not answer are the same
        // fact — this window cannot be judged right now — and both stop here
        // rather than propagating to any other window or feature.
        guard batch?.succeeded == true,
              let samples = try? await history.samples(
                provider: key.provider, label: key.label,
                since: now.addingTimeInterval(-SpikeGuardLimits.historyRetention))
        else {
            return engine.evaluate(
                input: input(baseline: nil, observation: nil, succeeded: false),
                tracker: tracker)
        }

        // `currentObservation` measures first-to-last of whatever it is given
        // and rejects a span over half an hour, so the caller — not the engine —
        // is what bounds "in progress" to the recent tail of the window. It
        // matches the window itself, tolerantly.
        let recent = samples.filter {
            $0.timestamp >= now.addingTimeInterval(-SpikeGuardLimits.maximumCurrentSpan)
        }
        let observation = baselines.currentObservation(samples: recent, key: key, now: now)
        // The burn being judged never contributes to the baseline it is judged
        // against.
        let baseline = window.resetsAt.flatMap { resetsAt in
            baselines.baseline(
                samples: samples, provider: key.provider, label: key.label,
                phase: baselines.resetPhase(label: key.label, resetsAt: resetsAt, at: now),
                excludingAfter: observation?.startedAt ?? now)
        }
        return engine.evaluate(
            input: input(baseline: baseline, observation: observation, succeeded: true),
            tracker: tracker)
    }

    // MARK: - Persistence (aggregate only)

    private func persist(_ evaluation: SpikeGuardEvaluation, key: SpikeWindowKey,
                         previous: SpikeGuardTracker?, now: Date, stamp: Int) async {
        // Opting out has to stop the writing, not merely delete what was there.
        guard !isStale(since: stamp) else { return }
        let tracker = evaluation.tracker
        if let eventID = tracker?.eventID {
            let assessment = evaluation.assessment
            // The TRACKER's phase, not the assessment's. A notified event whose
            // latest refresh could not be judged reads `.unavailable` (failed
            // batch or history read) or `.warmingUp` (no reset time) on the
            // assessment, and storing that would restore as `didNotify: false`
            // on the next launch — re-announcing the same event. The tracker
            // still knows it fired. Deriving it at the restore end instead
            // cannot work: `phase != .watching` would swallow the first alert
            // of an event that had not notified yet.
            let event = PersistedSpikeEvent(
                eventID: eventID, key: key,
                startedAt: tracker?.watchingSince ?? now, lastSeenAt: now, endedAt: nil,
                observedRate: Self.storable(assessment.observedRate),
                baselineMedianRate: Self.storable(assessment.baselineMedianRate),
                baselineP90Rate: Self.storable(assessment.baselineP90Rate),
                multiplier: Self.storable(assessment.multiplier),
                consumedPercent: Self.storable(assessment.consumedPercent),
                phase: engine.derivedPhase(tracker: tracker),
                userAction: tracker?.action ?? .none,
                remindAt: tracker?.remindAt)
            try? await events.upsertSpikeEvent(event)
        } else if let closed = previous?.eventID {
            try? await events.endSpikeEvent(eventID: closed, endedAt: now)
        }
    }

    /// The store rejects a non-finite or negative number outright, which would
    /// discard the whole event. An unmeasured field is zero, not a rejection.
    private static func storable(_ value: Double?) -> Double {
        guard let value, value.isFinite, value >= 0 else { return 0 }
        return value
    }

    /// Reconstructs trackers for events left open by a previous launch, so an
    /// already-notified spike resumes instead of announcing itself again.
    /// Contributors are deliberately not restored — they are rebuilt from
    /// fresh evidence or not shown at all.
    ///
    /// A stored event is re-keyed onto the live window it belongs to rather
    /// than trusting its own key: the engine discards a tracker whose key is
    /// not exactly equal, and a reset time that has been through SQLite
    /// routinely comes back a sub-microsecond off (see `evaluate`). An event
    /// with no live window left keeps its stored key, so the sweep at the end
    /// of `refresh` closes it instead of leaving it open forever.
    private func restoreOpenEventsIfNeeded(matching live: [SpikeWindowKey],
                                           stamp: Int) async {
        guard !hasRestored else { return }
        // Only after the read succeeds: latching first would forfeit restoration
        // for the whole process on one transient failure, and would let a
        // concurrent refresh skip restoration and then discard it.
        guard let stored = try? await events.activeSpikeEvents() else { return }
        // A delete or an opt-out landing while that read was in flight makes
        // this answer a pre-delete one: repopulating `trackers` from it would
        // resurrect the very events the user just removed. Not latching leaves
        // the retry to the next refresh, which reads the emptied table.
        guard !isStale(since: stamp) else { return }
        hasRestored = true
        for event in stored {
            let key = live.first {
                $0.provider == event.key.provider && $0.label == event.key.label
                    && SpikeGuardBaselineEngine.sameResetIdentity($0.resetsAt,
                                                                  event.key.resetsAt)
            } ?? event.key
            guard trackers[key] == nil else { continue }
            trackers[key] = SpikeGuardTracker(
                key: key, watchingSince: event.startedAt,
                lastEvaluatedAt: event.lastSeenAt, eventID: event.eventID,
                didNotify: event.phase == .active || event.phase == .cooldown,
                belowRearmCount: event.phase == .cooldown ? 1 : 0,
                action: event.userAction, remindAt: event.remindAt)
        }
    }

    /// Every window this refresh will actually judge.
    private func liveKeys(in snapshots: [UsageSnapshot]) -> [SpikeWindowKey] {
        snapshots
            .filter { $0.hasUsableUsage && Self.watchedProviders.contains($0.provider) }
            .flatMap { snapshot in
                snapshot.windows.filter { !$0.approximate }.map {
                    SpikeWindowKey(provider: snapshot.provider, label: $0.label,
                                   resetsAt: $0.resetsAt)
                }
            }
    }

    private func clearPublishedState() {
        generation += 1
        clearedAt = generation
        assessments = [:]
        contributors = [:]
        pendingNotifications = [:]
        trackers = [:]
    }

    // MARK: - Transient contributors

    /// Sessions recent enough to say anything about the burn happening now.
    /// A clock that ran backwards is as untrustworthy as a stale record, so
    /// the window is measured in both directions.
    ///
    /// A failed scan yields nothing even if it managed to collect some sessions
    /// before failing: a partial read is not the evidence a project claim rests
    /// on, and the window it belongs to is reported `.unavailable` anyway.
    private func liveSessions(_ batch: ActivityEvidenceBatch?,
                              now: Date) -> [ActivitySessionEvidence] {
        guard batch?.succeeded == true else { return [] }
        return (batch?.sessions ?? []).filter {
            abs(now.timeIntervalSince($0.lastActivityAt))
                <= SpikeGuardLimits.evidenceFreshness
        }
    }

    /// One row per project, most recently active first, capped.
    ///
    /// Only one project can be the likely major contributor, and only when it
    /// has strictly more live sessions than any other; otherwise every project
    /// is merely possible. Nothing here reads or writes persistence.
    private func contributorRows(_ sessions: [ActivitySessionEvidence])
        -> [SpikeContributor] {
        let groups = Dictionary(grouping: sessions, by: \.projectName)
        let peak = groups.values.map(\.count).max() ?? 0
        let hasSoleLeader = groups.values.filter { $0.count == peak }.count == 1

        return groups.map { name, rows in
            SpikeContributor(
                id: name, projectName: name, sessionCount: rows.count,
                lastActivityAt: rows.map(\.lastActivityAt).max() ?? .distantPast,
                category: dominantCategory(rows) ?? .unclassified,
                confidence: ActivityConfidence.lowest(rows.map(\.confidence)),
                likelihood: hasSoleLeader && rows.count == peak ? .likelyMajor : .possible)
        }
        .sorted {
            if $0.lastActivityAt != $1.lastActivityAt {
                return $0.lastActivityAt > $1.lastActivityAt
            }
            if $0.sessionCount != $1.sessionCount {
                return $0.sessionCount > $1.sessionCount
            }
            return $0.projectName < $1.projectName
        }
        .prefix(Self.maximumContributors)
        .map { $0 }
    }

    /// The category most of these sessions are doing, ties broken by the
    /// display order so the answer never depends on dictionary ordering.
    private func dominantCategory(_ sessions: [ActivitySessionEvidence])
        -> ActivityCategory? {
        let counts = Dictionary(sessions.map { ($0.category, 1) }, uniquingKeysWith: +)
        return counts.sorted {
            $0.value != $1.value
                ? $0.value > $1.value
                : Self.displayRank($0.key) < Self.displayRank($1.key)
        }.first?.key
    }

    private static func displayRank(_ category: ActivityCategory) -> Int {
        ActivityCategory.displayOrder.firstIndex(of: category) ?? .max
    }

    /// Naming projects only makes sense while something is actually happening.
    private static func showsContributors(_ phase: SpikeGuardPhase) -> Bool {
        switch phase {
        case .watching, .active, .cooldown: true
        case .disabled, .warmingUp, .normal, .unavailable: false
        }
    }
}
