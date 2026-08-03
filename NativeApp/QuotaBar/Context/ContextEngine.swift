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

    /// Ceiling on filesystem probes spent decoding a single encoded name.
    /// A pathological on-disk shape — many sibling directories whose names
    /// are hyphen-prefixes of each other — turns the backtracking search
    /// below into an exponential exploration of every composition of the
    /// segments whose prefixes exist. A genuine hit costs roughly one probe
    /// per path component and a genuine total miss costs one per segment,
    /// so 1,000 leaves enormous headroom for real input while capping the
    /// pathological case to something imperceptible. The budget resets for
    /// every encoded name, so one adversarial directory can't starve the
    /// rest of `~/.claude/projects`.
    private static let decodeProbeBudget = 1_000

    private static func decodePath(_ encoded: String, probeBudget: Int = decodeProbeBudget) -> ProjectRef? {
        var probesRemaining = probeBudget
        guard let resolved = resolve(Array(encoded.split(separator: "-")), from: "",
                                     probesRemaining: &probesRemaining)
        else { return nil }
        let url = URL(fileURLWithPath: resolved)
        return ProjectRef(name: url.lastPathComponent, path: url)
    }

    /// Test-only window into probe accounting: `projects(home:)` always
    /// decodes with `decodeProbeBudget`, but a test needs to supply a
    /// smaller or larger budget and observe how many probes a decode
    /// actually spent — an assertion on wall-clock time would be flaky.
    static func decodeProbeCount(_ encoded: String, budget: Int) -> (resolved: Bool, probesUsed: Int) {
        var probesRemaining = budget
        let result = resolve(Array(encoded.split(separator: "-")), from: "",
                             probesRemaining: &probesRemaining)
        return (result != nil, budget - probesRemaining)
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
    ///
    /// `"."` and `".."` are reserved directory entries that always exist as
    /// a side effect of the filesystem, not real project names — treating
    /// either as a resolved component would let a decoded name walk out of
    /// the directory it actually names via parent-directory traversal, so
    /// neither is ever accepted regardless of what `fileExists` reports.
    ///
    /// `probesRemaining` counts every `fileExists` call across the whole
    /// decode of one encoded name; once it hits zero the name is abandoned
    /// (`nil`), never partially resolved.
    private static func resolve<S: StringProtocol>(
        _ segments: [S], from base: String, probesRemaining: inout Int
    ) -> String? {
        guard !segments.isEmpty else { return base.isEmpty ? nil : base }
        var buffer = ""
        for (index, segment) in segments.enumerated() {
            buffer = buffer.isEmpty ? String(segment) : buffer + "-" + segment
            guard buffer != ".", buffer != ".." else { continue }
            guard probesRemaining > 0 else { return nil }
            probesRemaining -= 1

            let candidate = base + "/" + buffer
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
                  isDirectory.boolValue
            else { continue }
            if let result = resolve(Array(segments[(index + 1)...]), from: candidate,
                                    probesRemaining: &probesRemaining) {
                return result
            }
        }
        return nil
    }
}
