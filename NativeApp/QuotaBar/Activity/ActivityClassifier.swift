import Foundation

struct ActivityClassifier: Sendable {
    private struct Rule: Sendable {
        let category: ActivityCategory
        let phrases: [String]
    }

    /// Phrases, never bare words where a bare word would be ambiguous.
    ///
    /// Measured against real local sessions, the original list left about three
    /// quarters of genuine turns Unclassified: people report a symptom ("the
    /// button is not showing") far more often than they name a discipline
    /// ("debug"). Everything added here is an everyday phrasing that was being
    /// missed; nothing added weakens the score and margin rules below, so an
    /// ambiguous turn is still Unclassified rather than guessed.
    private static let rules: [Rule] = [
        Rule(category: .debugTest, phrases: [
            "debug", "fix the error", "fix the failure", "failing test",
            "crash", "exception", "stack trace", "root cause", "reproduce",
            // Symptom-first reports, which is how a bug usually arrives.
            "not working", "doesn't work", "does not work", "not showing",
            "isn't showing", "is broken", "it broke", "stuck here", "stuck on",
            "failing", "fails", "the error", "an error", "regression",
            "flaky", "hangs", "times out", "went wrong", "why is it",
        ]),
        Rule(category: .buildEdit, phrases: [
            "implement", "build", "create", "add a feature", "refactor",
            "modify", "update the code", "write the code",
            // Ordinary change requests.
            "add a", "add an", "add the", "make the", "make it", "rename",
            "move the", "wire up", "hook up", "support for", "please update",
            "change the", "remove the", "delete the", "extend the",
        ]),
        Rule(category: .planDesign, phrases: [
            "plan", "design", "architecture", "specification", "brainstorm",
            "wireframe", "proposal",
            // Deciding how to do something, before doing it.
            "should we", "shall we", "best way", "trade-off", "tradeoff",
            "approach for", "which approach", "roadmap", "milestone",
        ]),
        Rule(category: .reviewExplain, phrases: [
            "review", "audit", "explain", "summarize", "analyse", "analyze",
            "feedback", "what does", "why does",
            // Asking to be shown, without asking for a change.
            "how does", "how do you", "walk me through", "is this correct",
            "sanity check", "double check", "what is this", "why did you",
        ]),
        Rule(category: .researchExplore, phrases: [
            "research", "look up", "documentation", "compare", "explore",
            "investigate options", "find out",
            // Open-ended information gathering.
            "what are the options", "look into", "is there a way",
            "which library", "best practice", "any alternative", "docs for",
        ]),
    ]

    func classify(userText: String, toolNames: [String]) -> ActivityClassification {
        let text = String(userText.prefix(
            ActivityAttributionLimits.maximumUserTextCharacters)).lowercased()
        guard text.count >= 6 else {
            return ActivityClassification(category: .unclassified,
                                          confidence: .unclassified)
        }

        var scores = Dictionary(uniqueKeysWithValues:
            ActivityCategory.displayOrder.map { ($0, 0) })
        for rule in Self.rules {
            scores[rule.category, default: 0] += rule.phrases.reduce(0) {
                $0 + (text.contains($1) ? 3 : 0)
            }
        }

        let boundedTools = toolNames.prefix(
            ActivityAttributionLimits.maximumToolNamesPerSegment)
            .map { $0.lowercased() }
        let hasWrite = boundedTools.contains {
            ["edit", "write", "apply_patch", "notebookedit"].contains($0)
        }
        let hasSearch = boundedTools.contains {
            ["websearch", "webfetch", "search", "grep", "glob"].contains($0)
        }
        if hasWrite, scores[.buildEdit, default: 0] > 0 {
            scores[.buildEdit, default: 0] += 2
        }
        if hasWrite, scores[.debugTest, default: 0] > 0 {
            scores[.debugTest, default: 0] += 2
        }
        if hasSearch, scores[.researchExplore, default: 0] > 0 {
            scores[.researchExplore, default: 0] += 1
        }

        let ranked = scores
            .filter { $0.key != .unclassified }
            .sorted { lhs, rhs in
                lhs.value == rhs.value
                    ? ActivityCategory.displayOrder.firstIndex(of: lhs.key)!
                        < ActivityCategory.displayOrder.firstIndex(of: rhs.key)!
                    : lhs.value > rhs.value
            }
        guard let winner = ranked.first, winner.value >= 3 else {
            return ActivityClassification(category: .unclassified,
                                          confidence: .unclassified)
        }
        let runnerUp = ranked.dropFirst().first?.value ?? 0
        guard winner.value - runnerUp >= 2 else {
            return ActivityClassification(category: .unclassified,
                                          confidence: .unclassified)
        }
        return ActivityClassification(category: winner.key,
            confidence: winner.value >= 6 ? .high : .medium)
    }
}
