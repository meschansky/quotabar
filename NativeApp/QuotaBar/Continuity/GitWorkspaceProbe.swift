import Foundation

struct GitCommandResult: Equatable, Sendable {
    let exitCode: Int32
    let stdout: String
    let timedOut: Bool
    let truncated: Bool
}

protocol GitCommandRunning: Sendable {
    func run(arguments: [String], in directory: URL,
             timeout: TimeInterval, maximumBytes: Int) async -> GitCommandResult
}

protocol GitWorkspaceProbing: Sendable {
    func evidence(for projectURL: URL) async -> WorkspaceEvidence
    /// Commits landed since a baseline commit, as a `--stat` summary. Nil when
    /// it cannot be computed exactly — a guess here would misattribute work.
    func diffStat(for projectURL: URL, since baseline: String) async -> String?
}

extension GitWorkspaceProbing {
    func diffStat(for projectURL: URL, since baseline: String) async -> String? {
        nil
    }
}

/// Five bounded, read-only git commands with no shell interpolation.
struct GitWorkspaceProbe: GitWorkspaceProbing {
    private let runner: any GitCommandRunning

    init(runner: any GitCommandRunning = ProcessGitRunner()) {
        self.runner = runner
    }

    func evidence(for projectURL: URL) async -> WorkspaceEvidence {
        let timeout = ContinuityLimits.commandTimeout
        let maxBytes = ContinuityLimits.gitOutputBytes

        let branchResult = await runner.run(
            arguments: ["rev-parse", "--abbrev-ref", "HEAD"],
            in: projectURL, timeout: timeout, maximumBytes: maxBytes)
        let statusResult = await runner.run(
            arguments: ["status", "--short", "--untracked-files=normal"],
            in: projectURL, timeout: timeout, maximumBytes: maxBytes)
        let diffResult = await runner.run(
            arguments: ["diff", "--stat", "--", "."],
            in: projectURL, timeout: timeout, maximumBytes: maxBytes)
        let logResult = await runner.run(
            arguments: ["log", "-1", "--pretty=%s"],
            in: projectURL, timeout: timeout, maximumBytes: maxBytes)
        // Read-only, and the only value that can say whether the repository
        // moved between a handoff and its return.
        let headResult = await runner.run(
            arguments: ["rev-parse", "HEAD"],
            in: projectURL, timeout: timeout, maximumBytes: maxBytes)

        let branch = Self.singleLine(from: branchResult)
        let statusLines = Self.statusLines(from: statusResult)
        let diffStat = Self.trimmedBody(from: diffResult)
        let lastCommit = Self.singleLine(from: logResult)

        var issues: [String] = []
        if branchResult.timedOut || statusResult.timedOut
            || diffResult.timedOut || logResult.timedOut {
            issues.append("Git command timed out")
        }
        if statusResult.truncated || diffResult.truncated || logResult.truncated
            || branchResult.truncated {
            issues.append("Git output was truncated")
        }
        if branchResult.exitCode != 0, branch == nil {
            issues.append("Not a git repository or git is unavailable")
        } else if logResult.exitCode != 0, lastCommit == nil,
                  branchResult.exitCode == 0 {
            issues.append("Could not read the last commit")
        } else if statusResult.exitCode != 0 && !statusResult.timedOut {
            issues.append("Could not read git status")
        }

        let unavailable: String?
        if issues.isEmpty {
            unavailable = nil
        } else if branch == nil, statusLines.isEmpty, diffStat == nil, lastCommit == nil {
            unavailable = issues.first
        } else {
            unavailable = "Partial git evidence: " + issues.joined(separator: "; ")
        }

        return WorkspaceEvidence(
            branch: branch,
            statusLines: statusLines,
            diffStat: diffStat,
            lastCommitSubject: lastCommit,
            unavailableReason: unavailable,
            headSHA: Self.singleLine(from: headResult))
    }

    /// `git diff --stat <baseline>..HEAD`, refused unless the baseline is a
    /// full hex object name — never a ref, a range, or anything option-like.
    func diffStat(for projectURL: URL, since baseline: String) async -> String? {
        guard baseline.count == 40,
              baseline.allSatisfy({ $0.isHexDigit })
        else { return nil }

        let result = await runner.run(
            arguments: ["diff", "--stat", "\(baseline)..HEAD"],
            in: projectURL,
            timeout: ContinuityLimits.commandTimeout,
            maximumBytes: ContinuityLimits.gitOutputBytes)
        guard result.exitCode == 0, !result.timedOut, !result.truncated else {
            return nil
        }
        return Self.trimmedBody(from: result)
    }

    private static func singleLine(from result: GitCommandResult) -> String? {
        guard result.exitCode == 0, !result.timedOut else { return nil }
        let line = result.stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? nil : line
    }

    private static func trimmedBody(from result: GitCommandResult) -> String? {
        guard result.exitCode == 0, !result.timedOut else { return nil }
        let body = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? nil : body
    }

    private static func statusLines(from result: GitCommandResult) -> [String] {
        // Keep truncated status so partial success is not blanked.
        guard !result.timedOut else { return [] }
        guard result.exitCode == 0 || result.truncated else { return [] }
        return result.stdout
            .split(whereSeparator: \.isNewline)
            .map { line -> String in
                let raw = String(line)
                // Drop the two-character short status prefix when present.
                if raw.count >= 3 {
                    let prefix = raw.prefix(2)
                    if prefix.allSatisfy({ $0 == " " || $0.isLetter || $0 == "?" || $0 == "!" }) {
                        let rest = raw.dropFirst(2).trimmingCharacters(in: .whitespaces)
                        if !rest.isEmpty {
                            let marker = prefix.trimmingCharacters(in: .whitespaces)
                            return marker.isEmpty ? rest : "\(marker) \(rest)"
                        }
                    }
                }
                return raw.trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }
    }
}

/// `/usr/bin/git` with an argument array — never `/bin/sh -c`.
struct ProcessGitRunner: GitCommandRunning {
    func run(arguments: [String], in directory: URL,
             timeout: TimeInterval, maximumBytes: Int) async -> GitCommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Self.execute(
                    arguments: arguments, directory: directory,
                    timeout: timeout, maximumBytes: maximumBytes)
                continuation.resume(returning: result)
            }
        }
    }

    private static func execute(
        arguments: [String], directory: URL,
        timeout: TimeInterval, maximumBytes: Int
    ) -> GitCommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        // Never retain stderr for handoff evidence — it may contain paths.

        do {
            try process.run()
        } catch {
            return GitCommandResult(exitCode: -1, stdout: "",
                                    timedOut: false, truncated: false)
        }

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }

        var timedOut = false
        if process.isRunning {
            timedOut = true
            process.terminate()
            process.waitUntilExit()
        } else {
            process.waitUntilExit()
        }

        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        let truncated = data.count > maximumBytes
        let retained = truncated ? data.prefix(maximumBytes) : data
        let text = String(decoding: retained, as: UTF8.self)

        return GitCommandResult(
            exitCode: timedOut ? -1 : process.terminationStatus,
            stdout: text,
            timedOut: timedOut,
            truncated: truncated)
    }
}
