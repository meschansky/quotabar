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

    /// Byte offset already consumed per file, so each pass reads only what is
    /// new. Without this the scan would re-read hundreds of megabytes.
    private var offsets: [String: Int] = [:]

    func scan(projectsRoot: URL, since: Date?) -> Summary {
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

        summary.bytesRead += fresh.count
        offsets[path] = consumed + fresh.count

        // Split on the newline byte rather than decoding to String first —
        // UTF-8 continuation bytes never collide with 0x0A, so this is safe
        // and avoids paying for a whole-chunk String conversion.
        //
        // ponytail: a line with no trailing "\n" (file written mid-line
        // between passes) is parsed immediately rather than buffered for the
        // next pass. If it really is a partial write, JSON parsing fails and
        // it's counted in `linesSkipped` — never silently dropped, and never
        // double-counted since a bisected JSON object essentially never
        // parses validly on either side. Upgrade to a pending-tail buffer
        // per file if real transcripts turn out to be written non-atomically.
        for line in fresh.split(separator: 0x0A, omittingEmptySubsequences: true) {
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
            summary.callCounts[key, default: 0] += 1
            if let stamp, stamp > (summary.lastUsed[key] ?? .distantPast) {
                summary.lastUsed[key] = stamp
            }
        }
    }

    /// `mcp__drawio__open` belongs to the `drawio` server; everything else
    /// stands for itself.
    static func attribution(for toolName: String) -> String {
        guard toolName.hasPrefix("mcp__") else { return toolName }
        let parts = toolName.dropFirst(5).components(separatedBy: "__")
        guard let server = parts.first, !server.isEmpty else { return toolName }
        return "mcp:\(server)"
    }
}
