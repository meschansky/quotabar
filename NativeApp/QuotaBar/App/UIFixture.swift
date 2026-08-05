import Foundation

/// Canned provider data selected with `-uiFixture <name>` at launch.
///
/// Lets the UI be inspected and UI-tested in every state without touching the
/// user's real credentials, logs or history. Ignored unless the argument is
/// present, so a normal launch is unaffected.
enum UIFixture: String, CaseIterable {
    case healthy, warning, allError, learning, noProviders, onboardingClaude
    /// Copilot states: a roomy provider beside a tight one, nothing learned
    /// yet, a day the measurable capacity cannot cover, and an inferred quota
    /// with nothing measured beside it.
    case plannerReady, plannerLearning, noProviderFits, resetMakesTaskFit
    case approximateOnly, goalPartiallyCovered
    /// Subscription-coach states. The plan and period evidence these need is
    /// seeded into the fixture's own defaults suite, never real ones.
    case strongCancellation, subscriptionLearning, noPrices, mixedCurrencies
    /// Continuity Mode states — synthetic only; never reads real transcripts.
    case continuityReady, continuityAtRisk, continuityNoSession, continuityRiskWarning
    /// Activity Breakdown with the approved mockup values. Its evidence is
    /// canned in-process and its history is seeded, so it never reads the real
    /// home directory or any transcript.
    case activityBreakdown
    /// A sustained Claude spike with two synthetic local projects behind it.
    /// Its history and its session evidence are both canned in-process, so a
    /// fixture launch reads neither the real home directory nor a transcript.
    case spikeGuard

    static func fromLaunchArguments(
        _ arguments: [String] = CommandLine.arguments
    ) -> UIFixture? {
        guard let flag = arguments.firstIndex(of: "-uiFixture"),
              arguments.indices.contains(flag + 1) else { return nil }
        return UIFixture(rawValue: arguments[flag + 1])
    }

    /// Plans and completed periods this fixture needs, written into its own
    /// isolated defaults suite so no real subscription data is touched.
    func seed(_ settings: SettingsStore) {
        func periods(_ provider: ProviderID, _ peaks: [Double]) {
            var trackers = settings.periodTrackers
            trackers[SubscriptionEngine.key(provider: provider, label: "week")] =
                PeriodTracker(currentEnd: nil, currentPeak: 0,
                              done: peaks.map { CompletedPeriod(end: nil, peak: $0) })
            settings.periodTrackers = trackers
        }

        switch self {
        case .strongCancellation:
            periods(.claude, [72, 68, 75, 80, 71, 69, 74, 77])
            periods(.grok, [4, 3, 2, 5, 3, 2, 4, 3])
            settings.plans = [
                .claude: SubscriptionPlan(name: "Max 5×", monthlyCost: 100,
                                          currency: "USD"),
                .grok: SubscriptionPlan(name: "SuperGrok", monthlyCost: 30,
                                        currency: "USD"),
            ]
        case .subscriptionLearning:
            periods(.claude, [72])
            settings.plans = [.claude: SubscriptionPlan(name: "Max 5×",
                                                        monthlyCost: 100,
                                                        currency: "USD")]
        case .noPrices:
            periods(.claude, [72, 68, 75, 80])
            periods(.grok, [4, 3, 2, 5])
            settings.plans = [:]
        case .mixedCurrencies:
            periods(.claude, [72, 68, 75, 80])
            periods(.grok, [4, 3, 2, 5])
            settings.plans = [
                .claude: SubscriptionPlan(name: "Max 5×", monthlyCost: 100,
                                          currency: "USD"),
                .grok: SubscriptionPlan(name: "SuperGrok", monthlyCost: 30,
                                        currency: "EUR"),
            ]
        case .activityBreakdown:
            settings.activityBreakdownEnabled = true
        case .spikeGuard:
            // Spike Guard only; Activity Breakdown stays off, which is also the
            // proof that the shared scan does not need it.
            settings.spikeGuardEnabled = true
        case .continuityReady, .continuityAtRisk, .continuityNoSession,
             .continuityRiskWarning:
            settings.continuityEnabled = true
            settings.continuityAlertsEnabled = true
        default:
            break
        }
        settings.replaceProviderSelection(
            enabled: enabledProviderIDs,
            primary: enabledProviderIDs.contains(.claude)
                ? .claude : ProviderCatalog.ordered(enabledProviderIDs).first)
    }

    var enabledProviderIDs: Set<ProviderID> {
        switch self {
        case .noProviders:
            []
        case .onboardingClaude:
            [.claude]
        default:
            Set(providers.map(\.id).filter(ProviderCatalog.isUsageSupported))
        }
    }

    var providers: [any UsageProvider] {
        switch self {
        case .healthy:
            [FixtureProvider(id: .claude, percentages: [("5h", 22), ("week", 41)]),
             FixtureProvider(id: .codex, percentages: [("5h", 8), ("week", 15)]),
             FixtureProvider(id: .grok, percentages: [("week", 33)]),
             FixtureProvider(id: .gemini, percentages: [("~day", 12)],
                             approximate: true)]
        case .warning:
            [FixtureProvider(id: .claude, percentages: [("5h", 94), ("week", 88)]),
             FixtureProvider(id: .codex, percentages: [("5h", 61), ("week", 72)]),
             FixtureProvider(id: .grok, percentages: [("week", 97)]),
             FixtureProvider(id: .gemini, percentages: [("~day", 45)],
                             approximate: true)]
        case .allError:
            [FixtureProvider(id: .claude,
                             failure: .needsLogin("not signed in to Claude Code")),
             FixtureProvider(id: .codex, failure: .notInstalled("codex CLI not found")),
             FixtureProvider(id: .grok,
                             failure: .unavailable("no billing info in grok logs")),
             FixtureProvider(id: .gemini,
                             failure: .notInstalled("gemini CLI not found"))]
        case .learning:
            // One reading each: enough to show percentages, not enough to advise.
            [FixtureProvider(id: .claude, percentages: [("5h", 12)]),
             FixtureProvider(id: .codex, percentages: [("5h", 5)])]
        case .noProviders:
            []
        case .onboardingClaude:
            [FixtureProvider(id: .claude,
                             percentages: [("5h", 22), ("week", 41)])]
        case .plannerReady, .plannerLearning:
            [FixtureProvider(id: .claude, percentages: [("5h", 78), ("week", 55)]),
             FixtureProvider(id: .codex, percentages: [("5h", 14), ("week", 22)]),
             FixtureProvider(id: .grok, percentages: [("week", 30)]),
             FixtureProvider(id: .gemini, percentages: [("~day", 38)],
                             approximate: true)]
        case .noProviderFits, .goalPartiallyCovered:
            [FixtureProvider(id: .claude, percentages: [("5h", 96), ("week", 91)]),
             FixtureProvider(id: .codex, percentages: [("5h", 93), ("week", 89)]),
             FixtureProvider(id: .grok, percentages: [("week", 95)])]
        case .resetMakesTaskFit:
            // Nearly spent, but the five-hour window turns over shortly.
            [FixtureProvider(id: .claude, percentages: [("5h", 97)]),
             FixtureProvider(id: .codex, percentages: [("5h", 88), ("week", 76)])]
        case .strongCancellation, .subscriptionLearning, .noPrices,
             .mixedCurrencies:
            [FixtureProvider(id: .claude, percentages: [("5h", 34), ("week", 71)]),
             FixtureProvider(id: .codex, percentages: [("5h", 12), ("week", 22)]),
             FixtureProvider(id: .grok, percentages: [("week", 4)])]
        case .approximateOnly:
            [FixtureProvider(id: .gemini, percentages: [("~day", 24)],
                             approximate: true),
             FixtureProvider(id: .claude,
                             failure: .needsLogin("not signed in to Claude Code")),
             FixtureProvider(id: .codex, failure: .notInstalled("codex CLI not found"))]
        case .continuityReady, .continuityAtRisk, .continuityNoSession,
             .continuityRiskWarning:
            // Claude nearly spent, Codex roomy — capacity-only story for Continuity.
            [FixtureProvider(id: .claude, percentages: [("5h", 92), ("week", 70)]),
             FixtureProvider(id: .codex, percentages: [("5h", 12), ("week", 20)])]
        case .activityBreakdown:
            [FixtureProvider(id: .claude, percentages: [("5h", 10), ("week", 40)]),
             FixtureProvider(id: .codex, percentages: [("5h", 6)])]
        case .spikeGuard:
            // Claude burning hard, Codex roomy enough to be the recommendation.
            [FixtureProvider(id: .claude, percentages: [("5h", 62), ("week", 44)]),
             FixtureProvider(id: .codex, percentages: [("5h", 12), ("week", 20)])]
        }
    }

    var discoveryService: ProviderDiscoveryService {
        let detected: Set<ProviderID> = switch self {
        case .healthy, .warning:
            Set(ProviderCatalog.usageSupportedIDs)
        case .learning, .resetMakesTaskFit:
            [.claude, .codex]
        case .plannerReady, .plannerLearning:
            [.claude, .codex, .grok, .gemini]
        case .noProviderFits, .goalPartiallyCovered,
             .strongCancellation, .subscriptionLearning, .noPrices,
             .mixedCurrencies:
            [.claude, .codex, .grok]
        case .approximateOnly:
            [.gemini]
        case .onboardingClaude:
            [.claude]
        case .allError, .noProviders:
            []
        case .continuityReady, .continuityAtRisk, .continuityNoSession,
             .continuityRiskWarning, .activityBreakdown, .spikeGuard:
            [.claude, .codex]
        }
        return ProviderDiscoveryService { entry in
            ProviderDiscoveryEvidence(
                executableFound: detected.contains(entry.id),
                configurationFound: detected.contains(entry.id))
        }
    }
}

extension UIFixture {
    /// Evidence sources for a fixture launch. Always synthetic: a fixture must
    /// never open the real `~/.claude` or `~/.codex`, whatever the consent flag
    /// in its isolated defaults suite says.
    var activitySources: [any ActivityEvidenceSource] {
        switch self {
        case .activityBreakdown:
            [FixtureActivitySource(provider: .claude,
                                   segments: Self.mockupSegments)]
        case .spikeGuard:
            // Sessions only: Spike Guard reads live sessions, and a fixture
            // that also fed segments would be exercising the wrong consumer.
            [FixtureActivitySource(provider: .claude,
                                   sessions: Self.spikeSessions)]
        default:
            []
        }
    }

    /// Two synthetic projects, one clearly busier, so the card has both a
    /// likely major contributor and a merely possible one. Names only — a
    /// fixture cannot produce a path because it never reads one.
    private static var spikeSessions: [ActivitySessionEvidence] {
        [("RepWiser", UInt64(1), ActivityCategory.buildEdit),
         ("RepWiser", 2, .buildEdit),
         ("SchemaStruct", 3, .debugTest)].map { name, sessionKey, category in
            ActivitySessionEvidence(provider: .claude, sessionKey: sessionKey,
                                    projectName: name,
                                    lastActivityAt: fixtureNow,
                                    category: category, confidence: .medium)
        }
    }

    /// Usage history that makes the engine produce the approved mockup —
    /// 4.2 / 2.3 / 1.5 / 0.9 / 0.6 / 0.5 of a 10.0% five-hour window — through
    /// the real allocation path rather than by writing category rows directly.
    func seedHistory(_ history: HistoryStore) async {
        switch self {
        case .activityBreakdown:
            let resetsAt = Self.fixtureNow.addingTimeInterval(5_400)
            let samples = Self.mockupLadder.enumerated().map { index, percent in
                ActivitySample(timestamp: Self.sampleTime(index),
                               provider: .claude, label: "5h",
                               usedPercent: percent, resetsAt: resetsAt)
            }
            try? await history.append(samples: samples)
        case .spikeGuard:
            try? await history.append(samples: Self.spikeSamples)
            // A spike has to sustain across two evaluations five minutes apart,
            // which no single launch can do. Seeding the event this fixture's
            // spike already opened is how the card is active immediately — and
            // it is the real restore path, not a shortcut around it. The event
            // is recorded as already notified, so a fixture launch also cannot
            // post a notification.
            try? await history.upsertSpikeEvent(PersistedSpikeEvent(
                eventID: Self.spikeEventID,
                key: SpikeWindowKey(
                    provider: .claude, label: "5h",
                    resetsAt: Self.fixtureNow.addingTimeInterval(5_400)),
                startedAt: Self.fixtureNow.addingTimeInterval(-900),
                lastSeenAt: Self.fixtureNow.addingTimeInterval(-60), endedAt: nil,
                observedRate: 72, baselineMedianRate: 12, baselineP90Rate: 14,
                multiplier: 6, consumedPercent: 12, phase: .active,
                userAction: .none, remindAt: nil))
        default:
            break
        }
    }

    /// Fixed so a relaunch of the fixture continues the same event rather than
    /// leaving a second one open.
    private static let spikeEventID = UUID(
        uuidString: "5F1CA9E2-0000-4000-8000-000000000001")!

    /// A personal baseline plus a burn several times faster than it: four past
    /// days of ordinary late-phase usage (twelve samples, so more than the eight
    /// rate observations across two days a baseline demands), then three samples
    /// consuming 12% in ten minutes.
    ///
    /// Reset times are derived from `fixtureNow` the same way `FixtureProvider`
    /// derives the live window's, so the seeded burn and the live window are the
    /// same reset period.
    private static var spikeSamples: [ActivitySample] {
        var samples: [ActivitySample] = []
        for day in 1...4 {
            let anchor = fixtureNow.addingTimeInterval(-Double(day) * 86_400)
            let dayReset = anchor.addingTimeInterval(3_000)
            for step in 0...2 {
                samples.append(ActivitySample(
                    timestamp: anchor.addingTimeInterval(Double(step) * 600),
                    provider: .claude, label: "5h",
                    usedPercent: 20 + Double(step) * 2, resetsAt: dayReset))
            }
        }
        let resetsAt = fixtureNow.addingTimeInterval(5_400)
        for (offset, used) in [(-600.0, 50.0), (-300.0, 56.0), (-1.0, 62.0)] {
            samples.append(ActivitySample(
                timestamp: fixtureNow.addingTimeInterval(offset),
                provider: .claude, label: "5h", usedPercent: used,
                resetsAt: resetsAt))
        }
        return samples
    }

    /// A launch-time instant every fixture value is derived from, so the seeded
    /// samples, the seeded segments and the live snapshot agree.
    static let fixtureNow = Date()

    private static func sampleTime(_ index: Int) -> Date {
        fixtureNow.addingTimeInterval(TimeInterval(-3_600 + index * 500))
    }

    /// 0 → 4.2 → 6.5 → 8.0 → 8.9 → 9.5 → 10.0. The final step has no segment,
    /// so its 0.5 stays Unclassified exactly as the mockup shows.
    private static let mockupLadder: [Double] = [0, 4.2, 6.5, 8.0, 8.9, 9.5, 10.0]

    private static var mockupSegments: [ActivitySegmentEvidence] {
        let categories: [ActivityCategory] = [
            .buildEdit, .debugTest, .planDesign, .reviewExplain, .researchExplore,
        ]
        return categories.enumerated().map { index, category in
            ActivitySegmentEvidence(
                provider: .claude,
                startedAt: sampleTime(index).addingTimeInterval(1),
                endedAt: sampleTime(index + 1).addingTimeInterval(-1),
                category: category, confidence: .medium, usageWeight: nil)
        }
    }
}

/// Returns canned, already classified evidence. It opens no file, so a fixture
/// launch cannot read a transcript even by accident.
struct FixtureActivitySource: ActivityEvidenceSource {
    let provider: ProviderID
    var segments: [ActivitySegmentEvidence] = []
    var sessions: [ActivitySessionEvidence] = []

    func scan(home: URL, since: Date) async -> ActivityEvidenceBatch {
        var batch = ActivityEvidenceBatch()
        batch.segments = segments
        batch.sessions = sessions
        return batch
    }

    func reset() async {}
}

/// A provider that returns whatever the fixture says.
struct FixtureProvider: UsageProvider {
    let id: ProviderID
    var percentages: [(label: String, percent: Double)] = []
    var approximate = false
    var failure: ProviderError?

    func detect() async -> ConnectionState {
        switch failure {
        case nil:
            .connected
        case .notInstalled:
            .notInstalled
        case .needsLogin(let detail):
            .needsLogin(detail)
        case .invalidPayload(let detail), .unavailable(let detail):
            .unavailable(detail)
        case .timedOut:
            .unavailable("timed out")
        }
    }

    func fetchUsage(now: Date) async throws -> UsageSnapshot {
        if let failure { throw failure }
        return UsageSnapshot(
            provider: id,
            windows: percentages.map { entry in
                UsageWindow(label: entry.label, usedPercent: entry.percent,
                            resetsAt: now.addingTimeInterval(entry.label == "week"
                                                             ? 3 * 86_400 : 5_400),
                            approximate: approximate)
            },
            status: .ok, fetchedAt: now)
    }
}
