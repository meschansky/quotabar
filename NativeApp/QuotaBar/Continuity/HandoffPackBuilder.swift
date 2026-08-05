import Foundation

struct HandoffDraft: Equatable, Sendable {
    var objective: String
    var previousState: String
    var userNotes: String
}

struct HandoffPack: Equatable, Sendable {
    let source: ProviderID
    let target: ProviderID
    let projectURL: URL
    let generatedAt: Date
    let markdown: String
    let risks: [HandoffRisk]
    let launchCommand: String
}

/// Deterministic Markdown handoff packs and shell-quoted launch commands.
///
/// Never mutates or silently redacts the user's excerpts. Risks are returned
/// for the preview to display; the command is text only and is never executed.
struct HandoffPackBuilder: Sendable {

    init() {}

    func build(
        draft: HandoffDraft,
        source: ProviderID,
        target: ProviderID,
        projectURL: URL,
        evidence: WorkspaceEvidence,
        suggestion: ContinuitySuggestion?,
        risks: [HandoffRisk],
        generatedAt: Date,
        baseline: ContinuityGitBaseline? = nil,
        baselineDiffStat: String? = nil
    ) -> HandoffPack {
        var sections: [String] = []
        sections.append("# Continue this task")
        sections.append(contentsOf: [
            "",
            "## Safety first",
            "- Work in the existing repository and read its nearest instruction files.",
            "- Preserve all uncommitted and untracked work. Do not reset, restore, clean, or overwrite it.",
            "- Verify the current state before editing; continue from it instead of restarting.",
        ])

        // Cap free-text fields before assembly so section structure and notes
        // survive even when one field is oversized.
        let objective = capped(draft.objective)
        let previous = capped(draft.previousState)
        let notes = capped(draft.userNotes)

        sections.append("")
        sections.append("## Objective")
        sections.append(nonEmpty(objective) ?? "_(No objective provided.)_")

        sections.append("")
        sections.append("## Previous assistant state")
        sections.append(nonEmpty(previous) ?? "_(No previous assistant state captured.)_")

        sections.append("")
        sections.append("## Workspace evidence")
        sections.append(contentsOf: workspaceLines(projectURL: projectURL, evidence: evidence))

        if let baseline {
            sections.append("")
            sections.append("## Workspace since handoff")
            sections.append(contentsOf: sinceHandoffLines(
                baseline: baseline, evidence: evidence,
                baselineDiffStat: baselineDiffStat))
        }

        sections.append("")
        sections.append("## User notes")
        sections.append(nonEmpty(notes) ?? "_(None.)_")

        sections.append("")
        sections.append("## Capacity context")
        sections.append(capacityContext(
            source: source, target: target, suggestion: suggestion))

        sections.append("")
        sections.append("## First action")
        sections.append(
            "Inspect the repository instructions and current diff, confirm what is already complete, then continue the remaining work and run the relevant tests.")

        var markdown = sections.joined(separator: "\n")
        if markdown.count > ContinuityLimits.maximumPackCharacters {
            markdown = String(markdown.prefix(ContinuityLimits.maximumPackCharacters))
        }

        let executable = ProviderCatalog.entry(for: target)?.executableNames.first
            ?? target.rawValue
        let launchCommand = "cd -- \(Self.shellSingleQuote(projectURL.path)) && \(executable)"

        return HandoffPack(
            source: source,
            target: target,
            projectURL: projectURL,
            generatedAt: generatedAt,
            markdown: markdown,
            risks: risks,
            launchCommand: launchCommand)
    }

    static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - Sections

    private func workspaceLines(projectURL: URL, evidence: WorkspaceEvidence) -> [String] {
        var lines: [String] = ["- Project: \(projectURL.path)"]
        if let branch = evidence.branch {
            lines.append("- Branch: \(branch)")
        }
        if let subject = evidence.lastCommitSubject {
            lines.append("- Last commit: \(subject)")
        }
        if let reason = evidence.unavailableReason, evidence.branch == nil,
           evidence.statusLines.isEmpty, evidence.diffStat == nil,
           evidence.lastCommitSubject == nil {
            lines.append("- Git evidence unavailable: \(reason)")
            return lines
        }
        if let reason = evidence.unavailableReason {
            lines.append("- Note: \(reason)")
        }
        if evidence.statusLines.isEmpty {
            lines.append("- Working tree is clean.")
        } else {
            lines.append("- Working tree:")
            for status in evidence.statusLines.prefix(40) {
                lines.append("  - \(status)")
            }
        }
        if let stat = evidence.diffStat, !stat.isEmpty {
            lines.append("- Diff stat:")
            for line in stat.split(whereSeparator: \.isNewline).prefix(20) {
                lines.append("  \(line)")
            }
        }
        return lines
    }

    /// What the repository looked like when the outbound handoff was copied,
    /// against what it looks like now. Every line is an observation; none of
    /// it says who made the change or that the task is done.
    private func sinceHandoffLines(
        baseline: ContinuityGitBaseline,
        evidence: WorkspaceEvidence,
        baselineDiffStat: String?
    ) -> [String] {
        var lines: [String] = []
        if let head = baseline.headSHA {
            lines.append("- Commit at handoff: \(String(head.prefix(12)))")
        }
        if let current = evidence.headSHA {
            lines.append("- Commit now: \(String(current.prefix(12)))")
            if let head = baseline.headSHA {
                lines.append(head == current
                    ? "- No new commits since the handoff."
                    : "- The repository has moved since the handoff.")
            }
        }
        if let branch = baseline.branch, branch != evidence.branch {
            lines.append("- Branch at handoff: \(branch)")
        }
        lines.append(
            "- Working tree at handoff: \(baseline.changedFileCount) changed file(s).")
        lines.append(
            "- Working tree now: \(evidence.statusLines.count) changed file(s).")
        if baseline.statusDigest == ContinuityFingerprint.make(evidence.statusLines) {
            lines.append("- The working tree is unchanged since the handoff.")
        }
        if let stat = baselineDiffStat, !stat.isEmpty {
            lines.append("- Commits since the handoff:")
            for line in stat.split(whereSeparator: \.isNewline).prefix(20) {
                lines.append("  \(line)")
            }
        }
        lines.append(
            "- These are local observations only. Other people and tools may have changed this repository too, and nothing here says the task is finished.")
        return lines
    }

    private func capacityContext(
        source: ProviderID,
        target: ProviderID,
        suggestion: ContinuitySuggestion?
    ) -> String {
        let sourceName = source.displayName
        let targetName = target.displayName
        guard let suggestion else {
            return "QuotaBar prepared a local handoff from \(sourceName) to \(targetName). This is a capacity-oriented handoff, not a model-quality judgment or a guarantee of completion."
        }

        let reason: String
        switch suggestion.reason {
        case .cannotFitTypicalFeature:
            reason = "\(sourceName) may not have room for a typical feature"
        case .forecastRunningOut(let emptyIn, _):
            if let emptyIn {
                reason = "\(sourceName) may run out in about \(Self.formatDuration(emptyIn))"
            } else {
                reason = "\(sourceName) may run out before the reset"
            }
        }

        let capacity = String(format: "%.1f", suggestion.targetCapacityHours)
        var sentence =
            "QuotaBar suggested moving from \(sourceName) to \(targetName) because \(reason); \(targetName) has about \(capacity) hours available."
        if suggestion.targetRateEstimated {
            sentence += " Target capacity uses an estimated pace."
        }
        sentence +=
            " This is a capacity estimate, not a model-quality judgment or a guarantee of completion."
        return sentence
    }

    private func nonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : value
    }

    private func capped(_ value: String) -> String {
        String(value.prefix(ContinuityLimits.excerptCharacters))
    }

    private static func formatDuration(_ interval: TimeInterval) -> String {
        let minutes = Int((interval / 60).rounded())
        if minutes < 60 {
            return "\(max(minutes, 1)) minutes"
        }
        let hours = interval / 3600
        if hours < 10 {
            return String(format: "%.1f hours", hours)
        }
        return String(format: "%.0f hours", hours)
    }
}
