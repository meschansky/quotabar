import Foundation

/// Bounded, aggregate-only activity evidence from Codex rollout logs.
///
/// Only three record shapes are read: a `response_item` user `message` whose
/// `input_text` blocks form one real turn, a `response_item` function/tool call
/// `name`, and an `event_msg` `token_count` per-turn total. Assistant output,
/// reasoning, tool arguments, tool output, shell commands, `turn_context.cwd`,
/// and vendor session identifiers are never decoded into a retained model.
///
/// User text exists only in a scan-local segment until classification, exactly
/// as in `ClaudeActivityEvidenceSource`.
actor CodexActivityEvidenceSource: ActivityEvidenceSource {
    nonisolated let provider: ProviderID = .codex

    struct SafeStateSummary: Equatable, Sendable {
        let pendingSegmentCount: Int
        let retainedCursorCount: Int
        /// Retained transient sessions. A count only — never a name or key.
        var sessionCount = 0
    }

    private let reader: IncrementalActivityJSONLReader
    private let classifier: ActivityClassifier
    private var pending: [String: PendingSafeSegment] = [:]
    /// Transient, in-memory session evidence per retained rollout. Cleared by
    /// `reset()` and evicted with the bounded candidate set, exactly like the
    /// reader's cursors. Never persisted, logged, exported, or copied.
    private var sessions: [String: SessionState] = [:]
    private var sessionKeys = ActivitySessionKeyRegistry()

    /// The bounded facts needed to name a likely contributor: a display name,
    /// when the user last really spoke, and what that turn was about.
    private struct SessionState: Sendable {
        var projectName: String
        var lastActivityAt: Date
        var category: ActivityCategory
        var confidence: ActivityConfidence
    }

    private struct PendingSafeSegment: Sendable {
        var startedAt: Date
        var lastObservedAt: Date
        var classification: ActivityClassification
        var usageWeight: Double?
        var usageWeightPoisoned: Bool

        var evidence: ActivitySegmentEvidence {
            ActivitySegmentEvidence(
                provider: .codex,
                startedAt: startedAt,
                endedAt: max(startedAt, lastObservedAt),
                category: classification.category,
                confidence: classification.confidence,
                usageWeight: usageWeightPoisoned ? nil : usageWeight.flatMap {
                    $0.isFinite && $0 > 0 ? $0 : nil
                })
        }
    }

    /// Exists only during one `scan` call. `userText` is cleared as soon as the
    /// segment is converted to `PendingSafeSegment`.
    private struct LocalRawSegment {
        let startedAt: Date
        var lastObservedAt: Date
        var userText: String?
        var toolNames: [String]
        var usageWeight: Double?
        var usageWeightPoisoned: Bool
        let initialClassification: ActivityClassification
    }

    init(reader: IncrementalActivityJSONLReader = .init(),
         classifier: ActivityClassifier = .init()) {
        self.reader = reader
        self.classifier = classifier
    }

    func scan(home: URL, since: Date) async -> ActivityEvidenceBatch {
        await reader.discardMissingFiles()

        let root = home.appendingPathComponent(".codex/sessions", isDirectory: true)
        let candidates = Self.candidateFiles(under: root, since: since)
        let candidateKeys = Set(candidates.map { Self.key(for: $0.url) })
        await reader.retainOnly(candidates.map(\.url))
        pending = pending.filter { candidateKeys.contains($0.key) }
        sessions = sessions.filter { candidateKeys.contains($0.key) }
        sessionKeys.retainOnly(candidateKeys)

        var batch = ActivityEvidenceBatch()
        let decoder = JSONDecoder()

        for candidate in candidates {
            let key = Self.key(for: candidate.url)
            var result = await reader.read(
                candidate.url,
                maximumBytes: ActivityAttributionLimits.transcriptTailBytes)
            // A file seen for the first time is usually far larger than one
            // refresh may read. Start it at a record boundary near the end
            // rather than refusing it forever: usage from before the user
            // opted in is not attributable anyway.
            if result.outcome == .exceededMaximumBytes,
               await reader.seedTailIfUntracked(
                candidate.url,
                maximumBytes: ActivityAttributionLimits.transcriptTailBytes) {
                result = await reader.read(
                    candidate.url,
                    maximumBytes: ActivityAttributionLimits.transcriptTailBytes)
            }
            batch.filesOpened += result.opened ? 1 : 0
            batch.bytesRead += result.bytesRead
            if result.generationChanged {
                pending.removeValue(forKey: key)
                // A rotated or replaced file is a different session even though
                // the path is unchanged: drop what the old one disclosed so the
                // new one is issued its own key rather than inheriting one.
                sessions.removeValue(forKey: key)
                sessionKeys.remove(key)
            }

            switch result.outcome {
            case .failure, .exceededMaximumBytes:
                batch.succeeded = false
                continue
            case .noData:
                continue
            case .read:
                break
            }

            var raw: LocalRawSegment?
            var safe = pending[key]
            var safeWasUpdated = false
            var emittedForFile = 0
            // Scan-local only: the newest project display name this rollout
            // disclosed. The working directory it came from is already gone —
            // the decoder converted it and kept no path.
            var observedProject: String?

            for line in result.lines {
                guard let record = try? decoder.decode(CodexActivityRecord.self, from: line)
                else {
                    batch.linesSkipped += 1
                    continue
                }

                switch record.payload {
                case .project(let name):
                    observedProject = name
                case .ignored:
                    continue
                case .unsupported:
                    batch.linesSkipped += 1
                case let .user(timestamp, userText):
                    if var current = raw {
                        let classified = finalize(&current)
                        append(classified.evidence, to: &batch,
                               emittedForFile: &emittedForFile)
                    } else if let current = safe {
                        append(current.evidence, to: &batch,
                               emittedForFile: &emittedForFile)
                    }

                    let classification = classifier.classify(userText: userText, toolNames: [])
                    raw = LocalRawSegment(
                        startedAt: timestamp,
                        lastObservedAt: timestamp,
                        userText: userText,
                        toolNames: [],
                        usageWeight: nil,
                        usageWeightPoisoned: false,
                        initialClassification: classification)
                    safe = nil
                    safeWasUpdated = false

                case let .activity(timestamp, usage, toolName):
                    if var current = raw {
                        current.lastObservedAt = max(current.lastObservedAt, timestamp)
                        Self.absorb(usage, weight: &current.usageWeight,
                                    poisoned: &current.usageWeightPoisoned)
                        if let toolName,
                           current.toolNames.count
                               < ActivityAttributionLimits.maximumToolNamesPerSegment {
                            current.toolNames.append(toolName)
                        }
                        raw = current
                    } else if var current = safe {
                        current.lastObservedAt = max(current.lastObservedAt, timestamp)
                        Self.absorb(usage, weight: &current.usageWeight,
                                    poisoned: &current.usageWeightPoisoned)
                        safe = current
                        safeWasUpdated = true
                    }
                }
            }

            if var current = raw {
                let classified = finalize(&current)
                pending[key] = classified
                append(classified.evidence, to: &batch, emittedForFile: &emittedForFile)
            } else if let current = safe {
                pending[key] = current
                if safeWasUpdated {
                    append(current.evidence, to: &batch, emittedForFile: &emittedForFile)
                }
            } else {
                pending.removeValue(forKey: key)
            }
            updateSession(key: key, project: observedProject)
        }

        batch.sessions = emittedSessions()
        return batch
    }

    /// Records what this rollout's newest real user turn says about its
    /// session. A rollout whose scan produced no turn keeps whatever it last
    /// disclosed, so an idle session stays visible until its file leaves the
    /// candidate set.
    ///
    /// A rollout discloses its working directory once, in the `session_meta`
    /// record at the top of the file, so the retained name is what keeps a
    /// later incremental read attributable.
    private func updateSession(key: String, project: String?) {
        guard let segment = pending[key] else { return }
        guard let name = project ?? sessions[key]?.projectName else { return }
        sessions[key] = SessionState(
            projectName: name,
            lastActivityAt: segment.startedAt,
            category: segment.classification.category,
            confidence: segment.classification.confidence)
    }

    /// Newest activity first, then by key for a stable order, capped. The map
    /// key is a path and never leaves this type: only the issued number does.
    private func emittedSessions() -> [ActivitySessionEvidence] {
        var emitted: [ActivitySessionEvidence] = []
        emitted.reserveCapacity(sessions.count)
        for (path, state) in sessions {
            emitted.append(ActivitySessionEvidence(
                provider: provider,
                sessionKey: sessionKeys.key(forPath: path),
                projectName: state.projectName,
                lastActivityAt: state.lastActivityAt,
                category: state.category,
                confidence: state.confidence))
        }
        emitted.sort { lhs, rhs in
            if lhs.lastActivityAt != rhs.lastActivityAt {
                return lhs.lastActivityAt > rhs.lastActivityAt
            }
            return lhs.sessionKey < rhs.sessionKey
        }
        return Array(emitted.prefix(
            ActivitySessionEvidence.maximumSessionsPerSource))
    }

    func reset() async {
        pending.removeAll(keepingCapacity: false)
        sessions.removeAll(keepingCapacity: false)
        sessionKeys.reset()
        await reader.reset()
    }

    /// Aggregate-only state used to prove retained adapter/reader state stays
    /// bounded without exposing paths, offsets, identities, or source content.
    func safeState() async -> SafeStateSummary {
        SafeStateSummary(pendingSegmentCount: pending.count,
                         retainedCursorCount: await reader.retainedCursorCount(),
                         sessionCount: sessions.count)
    }

    /// Codex tool names are permitted activity signals, but a hostile record
    /// must not materialize an unbounded name in scan-local state.
    static func boundedToolName(_ value: String) -> String? {
        guard !value.isEmpty else { return nil }
        return String(value.prefix(200))
    }

    private func finalize(_ raw: inout LocalRawSegment) -> PendingSafeSegment {
        let text = raw.userText ?? ""
        let classification = raw.toolNames.isEmpty
            ? raw.initialClassification
            : classifier.classify(
                userText: text,
                toolNames: Array(raw.toolNames.prefix(
                    ActivityAttributionLimits.maximumToolNamesPerSegment)))
        raw.userText = nil
        return PendingSafeSegment(
            startedAt: raw.startedAt,
            lastObservedAt: raw.lastObservedAt,
            classification: classification,
            usageWeight: raw.usageWeight,
            usageWeightPoisoned: raw.usageWeightPoisoned)
    }

    private func append(_ evidence: ActivitySegmentEvidence,
                        to batch: inout ActivityEvidenceBatch,
                        emittedForFile: inout Int) {
        guard emittedForFile < ActivityAttributionLimits.maximumSegmentsPerFile else {
            batch.linesSkipped += 1
            return
        }
        batch.segments.append(evidence)
        emittedForFile += 1
    }

    private static func absorb(_ update: CodexUsageUpdate,
                               weight: inout Double?, poisoned: inout Bool) {
        guard !poisoned else { return }
        switch update {
        case .none:
            return
        case .overflow:
            weight = nil
            poisoned = true
        case .value(let addition):
            let total = (weight ?? 0) + addition
            guard total.isFinite, total >= 0 else {
                weight = nil
                poisoned = true
                return
            }
            weight = total
        }
    }

    // MARK: - Discovery

    private struct Candidate {
        let url: URL
        let modifiedAt: Date
    }

    private static func candidateFiles(under root: URL, since: Date) -> [Candidate] {
        let keys: Set<URLResourceKey> = [
            .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
        ]
        guard let walker = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles])
        else { return [] }

        var found: [Candidate] = []
        for case let url as URL in walker {
            let name = url.lastPathComponent
            guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl") else { continue }
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let modifiedAt = values.contentModificationDate,
                  modifiedAt >= since
            else { continue }
            found.append(Candidate(url: url, modifiedAt: modifiedAt))
        }

        return Array(found.sorted { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
            return key(for: lhs.url) < key(for: rhs.url)
        }.prefix(ActivityAttributionLimits.candidateFilesPerSource))
    }

    private static func key(for url: URL) -> String {
        url.standardizedFileURL.path
    }
}

// MARK: - Minimal permitted Codex JSON shapes

/// The only part of a `session_meta` record this feature reads. `cwd` is
/// converted to a bounded display name during decoding, so no path is ever
/// stored, returned, or logged.
private struct CodexSessionMeta: Decodable {
    let projectName: String?

    private enum CodingKeys: String, CodingKey { case cwd }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projectName = ActivitySessionEvidence.safeProjectDisplayName(
            try? container.decode(String.self, forKey: .cwd))
    }
}

private struct CodexActivityRecord: Decodable {
    enum Payload {
        case user(timestamp: Date, text: String)
        /// A permitted non-user signal: its timestamp, an optional per-turn
        /// usage total, and an optional safe tool name. Never any text.
        case activity(timestamp: Date, usage: CodexUsageUpdate, toolName: String?)
        /// A rollout's opening record, read for one thing only: its working
        /// directory, already reduced to a bounded display name. The record's
        /// id, instructions, and everything else stay undecoded.
        case project(name: String)
        case ignored
        case unsupported
    }

    let payload: Payload

    private enum CodingKeys: String, CodingKey {
        case timestamp, type, payload
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try? container.decode(String.self, forKey: .type)
        if type == "session_meta" {
            let name = (try? container.decode(CodexSessionMeta.self, forKey: .payload))?
                .projectName
            payload = name.map(Payload.project) ?? .ignored
            return
        }
        guard type == "response_item" || type == "event_msg" else {
            payload = .ignored
            return
        }
        guard let timestampText = try? container.decode(String.self, forKey: .timestamp),
              let timestamp = ISO8601.date(from: timestampText)
        else {
            payload = .unsupported
            return
        }
        guard let body = try? container.decode(CodexPayload.self, forKey: .payload) else {
            payload = .unsupported
            return
        }

        switch body.kind {
        case .userMessage(let text):
            guard let text else {
                // A user record whose only content is injected instructions,
                // environment context, or a non-text block is not a real turn.
                payload = .unsupported
                return
            }
            payload = .user(timestamp: timestamp, text: text)
        case .toolCall(let name):
            payload = .activity(timestamp: timestamp, usage: .none, toolName: name)
        case .usage(let update):
            payload = .activity(timestamp: timestamp, usage: update, toolName: nil)
        case .otherActivity:
            payload = .activity(timestamp: timestamp, usage: .none, toolName: nil)
        case .ignored:
            payload = .ignored
        }
    }
}

/// Decodes only the permitted payload discriminators. Every other field —
/// `arguments`, `output`, `cwd`, `id`, `instructions`, reasoning summaries,
/// image URLs, and shell actions — is left undecoded.
private struct CodexPayload: Decodable {
    enum Kind {
        case userMessage(String?)
        case toolCall(String?)
        case usage(CodexUsageUpdate)
        /// A permitted timing-only record, such as an assistant message whose
        /// text is deliberately not decoded.
        case otherActivity
        case ignored
    }

    let kind: Kind

    private enum CodingKeys: String, CodingKey {
        case type, role, content, name, info
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try? container.decode(String.self, forKey: .type)

        switch type {
        case "message":
            let role = try? container.decode(String.self, forKey: .role)
            switch role {
            case "user":
                kind = .userMessage(Self.userText(in: container))
            case "assistant":
                kind = .otherActivity
            default:
                // System and developer instructions never start a segment and
                // are not evidence of user activity.
                kind = .ignored
            }
        case "function_call", "custom_tool_call", "local_shell_call":
            let name = (try? container.decode(String.self, forKey: .name))
                .flatMap(CodexActivityEvidenceSource.boundedToolName)
            kind = .toolCall(name)
        case "token_count":
            kind = .usage((try? container.decode(CodexUsageInfo.self, forKey: .info))?
                .update ?? .none)
        case "function_call_output", "custom_tool_call_output", "reasoning":
            kind = .ignored
        default:
            kind = .ignored
        }
    }

    /// Codex wraps injected instructions and environment blocks in ordinary
    /// user records. These established local prefixes are control payloads,
    /// not a real user turn.
    private static let injectedPrefixes = [
        "<user_instructions", "<environment_context", "<system-reminder",
        "<INSTRUCTIONS", "## My request for Codex:", "[Image:",
    ]

    private static func userText(
        in container: KeyedDecodingContainer<CodingKeys>
    ) -> String? {
        if let plain = try? container.decode(String.self, forKey: .content) {
            return bounded(plain)
        }
        guard let blocks = try? container.decode([InputTextBlock].self, forKey: .content)
        else { return nil }

        var joined = ""
        for block in blocks {
            guard let part = block.text, !part.isEmpty else { continue }
            let separator = joined.isEmpty ? "" : "\n"
            let remaining = ActivityAttributionLimits.maximumUserTextCharacters
                - joined.count
            guard remaining > separator.count else { break }
            joined += separator
            joined += String(part.prefix(remaining - separator.count))
            if joined.count >= ActivityAttributionLimits.maximumUserTextCharacters {
                break
            }
        }
        return joined.isEmpty ? nil : joined
    }

    private static func bounded(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !injectedPrefixes.contains(where: trimmed.hasPrefix)
        else { return nil }
        return String(trimmed.prefix(
            ActivityAttributionLimits.maximumUserTextCharacters))
    }

    private struct InputTextBlock: Decodable {
        let text: String?

        private enum CodingKeys: String, CodingKey { case type, text }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard (try? container.decode(String.self, forKey: .type)) == "input_text",
                  let value = try? container.decode(String.self, forKey: .text)
            else {
                text = nil
                return
            }
            text = CodexPayload.bounded(value)
        }
    }
}

/// Only `last_token_usage` is read. `total_token_usage` is cumulative for the
/// whole rollout, so using it would make later segments look heavier than
/// earlier ones; an absent weight correctly falls back to Unclassified.
private struct CodexUsageInfo: Decodable {
    let update: CodexUsageUpdate

    private enum CodingKeys: String, CodingKey {
        case lastTokenUsage = "last_token_usage"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        update = (try? container.decode(CodexTokenUsage.self, forKey: .lastTokenUsage))?
            .update ?? .none
    }
}

private struct CodexTokenUsage: Decodable {
    let update: CodexUsageUpdate

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case inputTokens = "input_tokens"
        case cachedInputTokens = "cached_input_tokens"
        case outputTokens = "output_tokens"
        case reasoningOutputTokens = "reasoning_output_tokens"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var sawInvalid = false
        let values = CodingKeys.allCases.compactMap { key -> Double? in
            guard container.contains(key) else { return nil }
            guard let value = try? container.decode(Double.self, forKey: key),
                  value.isFinite, value >= 0
            else {
                sawInvalid = true
                return nil
            }
            return value
        }
        guard !sawInvalid else {
            update = .overflow
            return
        }
        guard !values.isEmpty else {
            update = .none
            return
        }
        let sum = values.reduce(0, +)
        update = sum.isFinite ? .value(sum) : .overflow
    }
}

private enum CodexUsageUpdate {
    case none
    case value(Double)
    case overflow
}
