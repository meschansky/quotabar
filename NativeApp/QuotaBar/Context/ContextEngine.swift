import Foundation

/// Merges every CLI's configuration into one ledger. Pure over its inputs.
struct ContextEngine: Sendable {

    let sources: [any ContextSource]

    init(sources: [any ContextSource] = [
        ClaudeContextSource(), CodexContextSource(),
        GeminiContextSource(), GrokContextSource(),
    ]) {
        self.sources = sources
    }

    func ledger(home: URL,
                project: ProjectRef?,
                measured: MeasuredStartup?) -> ContextLedger {
        ContextLedger(
            items: sources.flatMap { $0.scan(home: home, project: project) },
            scope: project.map { .project($0.name) } ?? .global,
            measured: measured)
    }

    /// Projects the user has actually worked in, read from the directory names
    /// under `~/.claude/projects`. The disk is never crawled.
    ///
    /// Those names encode a path with `/` rewritten to `-`, which is lossy: a
    /// directory legitimately containing a hyphen decodes ambiguously. Rather
    /// than guess, every candidate split is tested against the filesystem and
    /// only an existing directory is offered.
    func projects(home: URL) -> [ProjectRef] {
        let root = home.appendingPathComponent(".claude/projects")
        return ContextFile.directories(in: root)
            .compactMap { Self.decodePath($0.lastPathComponent) }
            .sorted { $0.name < $1.name }
    }

    /// Rebuilds a `/`-to-`-` encoded path left to right, one directory
    /// component at a time.
    ///
    /// For each component, the shortest reading — the next raw `-`-separated
    /// segment on its own — is tried first. Only when that path does not
    /// exist on disk does the segment get folded into a growing buffer with
    /// the segments that follow it (not the ones before it: the ambiguity a
    /// real hyphen creates is with what comes *after* it, e.g. `my-app` is
    /// `my` + `app`, not the previous directory + `my`). The buffer keeps
    /// absorbing segments until a match appears or the input runs out.
    ///
    /// This means when two readings both exist on disk — `a/b/c` and
    /// `a/b-c` for the same encoded `a-b-c` — the decoder deterministically
    /// prefers the one with more path separators, because it always tries a
    /// segment alone before trying to merge it with what follows.
    ///
    /// A directory that no longer exists never partially resolves: if any
    /// component's buffer never finds a match, the whole name is dropped.
    private static func decodePath(_ encoded: String) -> ProjectRef? {
        let segments = encoded
            .split(separator: "-", omittingEmptySubsequences: false)
            .filter { !$0.isEmpty }
        guard !segments.isEmpty else { return nil }

        var resolved = ""
        var pending = ""
        for segment in segments {
            let candidate = pending.isEmpty ? String(segment) : pending + "-" + segment
            let candidatePath = resolved + "/" + candidate
            if FileManager.default.fileExists(atPath: candidatePath) {
                resolved = candidatePath
                pending = ""
            } else {
                pending = candidate
            }
        }
        guard pending.isEmpty, !resolved.isEmpty else { return nil }

        let url = URL(fileURLWithPath: resolved)
        return ProjectRef(name: url.lastPathComponent, path: url)
    }
}
