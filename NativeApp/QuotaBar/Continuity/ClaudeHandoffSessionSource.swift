import Foundation

/// Bounded Claude Code JSONL handoff extraction.
///
/// Reads only recent `.jsonl` files under `~/.claude/projects`, keeps at most
/// the newest 20 candidates, and retains only the latest user and assistant
/// text blocks — never tool inputs, outputs, or metadata payloads.
struct ClaudeHandoffSessionSource: HandoffSessionSource {
    let provider: ProviderID = .claude

    func recentSessions(home: URL, since: Date) async -> [HandoffSession] {
        let root = home.appendingPathComponent(".claude/projects")
        let candidates = Self.candidateFiles(under: root)
            .filter { $0.modified >= since }
            .prefix(ContinuityLimits.candidateFilesPerSource)

        var sessions: [HandoffSession] = []
        for candidate in candidates {
            if let session = parse(file: candidate.url, modifiedAt: candidate.modified) {
                sessions.append(session)
            }
        }
        return sessions
    }

    // MARK: - Discovery

    private static func candidateFiles(under root: URL) -> [(url: URL, modified: Date)] {
        let keys: [URLResourceKey] = [
            .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
        ]
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]) else { return [] }

        var found: [(url: URL, modified: Date)] = []
        for case let url as URL in walker {
            guard url.pathExtension == "jsonl" else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else {
                continue
            }
            found.append((url, values?.contentModificationDate ?? .distantPast))
        }
        return found.sorted { $0.modified > $1.modified }
    }

    // MARK: - Parsing

    private func parse(file url: URL, modifiedAt: Date) -> HandoffSession? {
        let lines = TranscriptTailReader.completeLines(
            at: url, maximumBytes: ContinuityLimits.transcriptTailBytes)

        var projectPath: String?
        var vendorSessionID: String?
        var latestUser: String?
        var latestAssistant: String?

        // Oldest → newest so the final matching text wins.
        for line in lines {
            guard let data = line.data(using: .utf8),
                  let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }

            if let cwd = record["cwd"] as? String, !cwd.isEmpty {
                projectPath = cwd
            }
            if let sid = record["sessionId"] as? String, !sid.isEmpty {
                vendorSessionID = sid
            }

            let type = record["type"] as? String
            guard type == "user" || type == "assistant" else { continue }
            // Injected skill/hook payloads and subagent transcripts are not
            // the user's own words.
            guard record["isMeta"] as? Bool != true,
                  record["isSidechain"] as? Bool != true,
                  let message = record["message"] as? [String: Any]
            else { continue }

            let text: String?
            if let blocks = message["content"] as? [[String: Any]] {
                text = Self.joinedText(from: blocks)
            } else if let plain = message["content"] as? String {
                // Typed prompts are stored as a bare string, not a block list.
                text = Self.usableText(plain)
            } else {
                continue
            }
            guard let text, !text.isEmpty else { continue }
            if type == "user" {
                latestUser = text
            } else {
                latestAssistant = text
            }
        }

        guard let projectPath else { return nil }
        let projectURL = URL(fileURLWithPath: projectPath, isDirectory: true)
        guard Self.isDirectory(projectURL) else { return nil }

        let standardized = url.standardizedFileURL.path
        let id = ContinuityFingerprint.make([
            provider.rawValue,
            vendorSessionID ?? "",
            standardized,
            String(modifiedAt.timeIntervalSince1970),
        ])

        return HandoffSession(
            id: id,
            provider: provider,
            transcriptURL: url,
            projectURL: projectURL,
            modifiedAt: modifiedAt,
            latestUserText: latestUser,
            latestAssistantText: latestAssistant)
    }

    /// Accept only text blocks; ignore tool_use, tool_result, and other shapes.
    private static func joinedText(from blocks: [[String: Any]]) -> String? {
        var parts: [String] = []
        for block in blocks {
            guard block["type"] as? String == "text",
                  let text = block["text"] as? String,
                  let usable = usableText(text)
            else { continue }
            parts.append(usable)
        }
        guard !parts.isEmpty else { return nil }
        let joined = parts.joined(separator: "\n")
        return String(joined.prefix(ContinuityLimits.excerptCharacters))
    }

    /// Harness-injected pseudo-prompts read as an objective but are not one.
    private static let injectedPrefixes = [
        "<system-reminder", "<command-name", "<command-message", "<command-args",
        "<local-command-", "[Image:", "Caveat:",
    ]

    private static func usableText(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !injectedPrefixes.contains(where: trimmed.hasPrefix)
        else { return nil }
        return String(trimmed.prefix(ContinuityLimits.excerptCharacters))
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        else { return false }
        return isDir.boolValue
    }
}
