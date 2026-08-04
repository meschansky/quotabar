import Foundation

/// Canned provider data selected with `-uiFixture <name>` at launch.
///
/// Lets the UI be inspected and UI-tested in every state without touching the
/// user's real credentials, logs or history. Ignored unless the argument is
/// present, so a normal launch is unaffected.
enum UIFixture: String, CaseIterable {
    case healthy, warning, allError, learning
    /// Copilot states: a roomy provider beside a tight one, nothing learned
    /// yet, a day the measurable capacity cannot cover, and an inferred quota
    /// with nothing measured beside it.
    case plannerReady, plannerLearning, noProviderFits, resetMakesTaskFit
    case approximateOnly, goalPartiallyCovered

    static func fromLaunchArguments(
        _ arguments: [String] = CommandLine.arguments
    ) -> UIFixture? {
        guard let flag = arguments.firstIndex(of: "-uiFixture"),
              arguments.indices.contains(flag + 1) else { return nil }
        return UIFixture(rawValue: arguments[flag + 1])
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
                             failure: .needsLogin("re-login: open Claude Code")),
             FixtureProvider(id: .codex, failure: .notInstalled("codex CLI not found")),
             FixtureProvider(id: .grok,
                             failure: .unavailable("no billing info in grok logs")),
             FixtureProvider(id: .gemini,
                             failure: .notInstalled("gemini CLI not found"))]
        case .learning:
            // One reading each: enough to show percentages, not enough to advise.
            [FixtureProvider(id: .claude, percentages: [("5h", 12)]),
             FixtureProvider(id: .codex, percentages: [("5h", 5)])]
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
        case .approximateOnly:
            [FixtureProvider(id: .gemini, percentages: [("~day", 24)],
                             approximate: true),
             FixtureProvider(id: .claude,
                             failure: .needsLogin("re-login: open Claude Code")),
             FixtureProvider(id: .codex, failure: .notInstalled("codex CLI not found"))]
        }
    }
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
