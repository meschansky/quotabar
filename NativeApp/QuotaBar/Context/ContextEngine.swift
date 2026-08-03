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
    /// only an existing directory is offered. Two encoded names that resolve
    /// to the same real directory are deduplicated.
    func projects(home: URL) -> [ProjectRef] {
        let root = home.appendingPathComponent(".claude/projects")
        var seenPaths = Set<URL>()
        return ContextFile.directories(in: root)
            .compactMap { Self.decodePath($0.lastPathComponent) }
            .filter { seenPaths.insert($0.path).inserted }
            .sorted { $0.name < $1.name }
    }

    private static func decodePath(_ encoded: String) -> ProjectRef? {
        guard let resolved = resolve(Array(encoded.split(separator: "-")), from: "")
        else { return nil }
        let url = URL(fileURLWithPath: resolved)
        return ProjectRef(name: url.lastPathComponent, path: url)
    }

    /// Resolves `segments` onto real directories under `base`, one component
    /// at a time. A segment is tried alone first — the "/" reading — so when
    /// two readings both exist on disk (`a/b/c` and `a/b-c` for the same
    /// encoded `a-b-c`), the shallower split with more path separators wins.
    ///
    /// Only when a greedy commit leads to a dead end further down the path
    /// does it backtrack and grow the current component by absorbing the
    /// segments that follow it — which is both how a directory name
    /// containing a real hyphen (`my-app`) still resolves, and how a sibling
    /// that shadows a shorter prefix (`dev` next to `dev-tools`) doesn't
    /// silently drop the longer one. A component whose buffer never matches
    /// anything on disk fails the whole name rather than a truncated path.
    private static func resolve<S: StringProtocol>(_ segments: [S], from base: String) -> String? {
        guard !segments.isEmpty else { return base.isEmpty ? nil : base }
        var buffer = ""
        for (index, segment) in segments.enumerated() {
            buffer = buffer.isEmpty ? String(segment) : buffer + "-" + segment
            let candidate = base + "/" + buffer
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
                  isDirectory.boolValue
            else { continue }
            if let result = resolve(Array(segments[(index + 1)...]), from: candidate) {
                return result
            }
        }
        return nil
    }
}
