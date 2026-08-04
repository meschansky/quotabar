import Foundation

/// Reads Claude Code transcripts to learn two things the filesystem cannot
/// tell us: what a session actually cost, and which tools are going unused.
///
/// Off unless the user turns it on. Three fields are extracted — tool-use
/// names, their timestamps, and assistant `usage` totals — and only aggregates
/// are kept. Message text never leaves the parse loop, and none of this is
/// ever written to a diagnostics export.
actor SessionEvidence {

    struct Summary: Equatable, Sendable {
        /// Keyed by `mcp:<server>` for MCP tools, bare tool name otherwise.
        var callCounts: [String: Int] = [:]
        var lastUsed: [String: Date] = [:]
        var measured: MeasuredStartup?
        var linesSkipped = 0
        var bytesRead = 0
        /// How many transcripts were actually opened this pass — the real
        /// measure of I/O avoided, since `bytesRead == 0` alone can't tell a
        /// genuine skip from a re-read that forgot to count its bytes.
        var filesOpened = 0
    }

    /// Far enough back to judge a 30-day unused window with margin.
    static let lookback: TimeInterval = 45 * 86_400

    /// Byte offset already consumed per file, so each pass reads only what is
    /// new. Without this the scan would re-read hundreds of megabytes.
    private var offsets: [String: Int] = [:]

    /// Real tool and MCP server names are well under 100 characters; this
    /// gives headroom without letting a corrupt or hostile transcript retain
    /// a megabyte-long "name" as a dictionary key.
    private static let maxKeyLength = 200
    /// A real project uses a few dozen tools and MCP servers at most. This
    /// caps worst-case memory from a transcript that invents thousands of
    /// distinct fake tool names — further new keys are dropped, existing
    /// ones keep counting normally.
    private static let maxDistinctKeys = 500

    func scan(projectsRoot: URL, since: Date?) -> Summary {
        // Deleted transcripts must not keep their offset around forever.
        offsets = offsets.filter { FileManager.default.fileExists(atPath: $0.key) }

        var summary = Summary()
        guard let walker = FileManager.default.enumerator(
            at: projectsRoot, includingPropertiesForKeys: nil) else { return summary }

        for case let url as URL in walker where url.pathExtension == "jsonl" {
            read(url, into: &summary, since: since)
        }
        return summary
    }

    /// Stats the file before touching it: an unchanged size means the file is
    /// never opened at all. A file that's grown is opened once, seeked to the
    /// stored offset, and only its new bytes are read. A file that's shrunk
    /// (truncated or replaced) is treated as new and rescanned from zero
    /// rather than seeking past its new end.
    private func read(_ url: URL, into summary: inout Summary, since: Date?) {
        let path = url.path
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        else { return }

        var consumed = offsets[path] ?? 0
        if size < consumed { consumed = 0 }

        guard size > consumed else {
            offsets[path] = consumed
            return
        }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        summary.filesOpened += 1

        guard (try? handle.seek(toOffset: UInt64(consumed))) != nil,
              let fresh = try? handle.readToEnd(), !fresh.isEmpty
        else { return }

        // Physically read either way, so this counts against "how much did we
        // pull off disk" even for a chunk that turns out to be one giant
        // partial line below.
        summary.bytesRead += fresh.count

        // The offset only advances past whole lines. A chunk cut off
        // mid-line (the file was written between passes) is left entirely
        // unconsumed — offsets[path] stays where it was — so the next pass
        // re-reads from the same point, sees the rest of the line that was
        // appended meanwhile, and parses the complete record. Advancing past
        // it here would drop that record's tool calls and usage for good.
        guard let lastNewline = fresh.lastIndex(of: 0x0A) else { return }
        let complete = fresh[fresh.startIndex...lastNewline]
        offsets[path] = consumed + complete.count

        // Split on the newline byte rather than decoding to String first —
        // UTF-8 continuation bytes never collide with 0x0A, so this is safe
        // and avoids paying for a whole-chunk String conversion.
        for line in complete.split(separator: 0x0A, omittingEmptySubsequences: true) {
            parseLine(Data(line), into: &summary, since: since)
        }
    }

    private func parseLine(_ data: Data, into summary: inout Summary, since: Date?) {
        guard let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            summary.linesSkipped += 1
            return
        }
        absorb(record, into: &summary, since: since)
    }

    private func absorb(_ record: [String: Any],
                        into summary: inout Summary,
                        since: Date?) {
        let stamp = (record["timestamp"] as? String).flatMap(ISO8601.date(from:))
        if let since, let stamp, stamp < since { return }

        guard let message = record["message"] as? [String: Any] else { return }

        if let usage = message["usage"] as? [String: Any], summary.measured == nil {
            let creation = usage["cache_creation_input_tokens"] as? Int ?? 0
            let read = usage["cache_read_input_tokens"] as? Int ?? 0
            let total = creation + read
            if total > 0 {
                summary.measured = MeasuredStartup(
                    cli: .claude, tokens: total, at: stamp ?? Date())
            }
        }

        guard let blocks = message["content"] as? [[String: Any]] else { return }
        for block in blocks where block["type"] as? String == "tool_use" {
            guard let name = block["name"] as? String else { continue }
            let key = Self.attribution(for: name)

            // Cap distinct keys retained: once at the limit, only tools
            // already being tracked keep counting — a corrupt or hostile
            // transcript inventing endless fake tool names can't grow
            // retained memory without bound.
            let isNewKey = summary.callCounts[key] == nil
            guard !isNewKey || summary.callCounts.count < Self.maxDistinctKeys else { continue }

            summary.callCounts[key, default: 0] += 1
            if let stamp, stamp > (summary.lastUsed[key] ?? .distantPast) {
                summary.lastUsed[key] = stamp
            }
        }
    }

    /// `mcp__drawio__open` belongs to the `drawio` server; everything else
    /// stands for itself. The name is bounded first so an absurdly long
    /// tool name can't retain unbounded text as a dictionary key.
    static func attribution(for toolName: String) -> String {
        let bounded = String(toolName.prefix(Self.maxKeyLength))
        guard bounded.hasPrefix("mcp__") else { return bounded }
        let parts = bounded.dropFirst(5).components(separatedBy: "__")
        guard let server = parts.first, !server.isEmpty else { return bounded }
        return "mcp:\(server)"
    }
}
