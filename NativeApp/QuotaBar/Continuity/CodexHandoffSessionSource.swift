import Foundation

/// Bounded Codex rollout JSONL handoff extraction.
///
/// Reads only `rollout-*.jsonl` under `~/.codex/sessions`, keeps at most the
/// newest 20 candidates, and retains only user `input_text` and assistant
/// `output_text` message content. Never extracts tool inputs, reasoning, or
/// command output.
struct CodexHandoffSessionSource: HandoffSessionSource {
    let provider: ProviderID = .codex

    func recentSessions(home: URL, since: Date) async -> [HandoffSession] {
        let root = home.appendingPathComponent(".codex/sessions")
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
            let name = url.lastPathComponent
            guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl") else { continue }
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

        for line in lines {
            guard let data = line.data(using: .utf8),
                  let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }

            let type = record["type"] as? String
            let payload = record["payload"] as? [String: Any]

            if type == "turn_context",
               let cwd = payload?["cwd"] as? String, !cwd.isEmpty {
                projectPath = cwd
            }
            if let sid = (record["session_id"] as? String)
                ?? (payload?["session_id"] as? String),
               !sid.isEmpty {
                vendorSessionID = sid
            }

            guard type == "response_item",
                  let payload,
                  payload["type"] as? String == "message",
                  let role = payload["role"] as? String,
                  let content = payload["content"] as? [[String: Any]]
            else { continue }

            if role == "user",
               let text = Self.joinedText(from: content, type: "input_text") {
                latestUser = text
            } else if role == "assistant",
                      let text = Self.joinedText(from: content, type: "output_text") {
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

    private static func joinedText(from blocks: [[String: Any]], type expected: String) -> String? {
        var parts: [String] = []
        for block in blocks {
            guard block["type"] as? String == expected,
                  let text = block["text"] as? String
            else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            parts.append(String(trimmed.prefix(ContinuityLimits.excerptCharacters)))
        }
        guard !parts.isEmpty else { return nil }
        let joined = parts.joined(separator: "\n")
        return String(joined.prefix(ContinuityLimits.excerptCharacters))
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        else { return false }
        return isDir.boolValue
    }
}
