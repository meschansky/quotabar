import Foundation

/// Bounded, aggregate-only activity evidence from Claude Code transcripts.
///
/// User text exists only in a scan-local segment until classification. The
/// actor retains only already classified evidence between incremental reads;
/// assistant prose, tool payloads, record bytes, and transcript fields that
/// are not explicitly permitted are never decoded into retained models.
actor ClaudeActivityEvidenceSource: ActivityEvidenceSource {
    nonisolated let provider: ProviderID = .claude

    struct SafeStateSummary: Equatable, Sendable {
        let pendingSegmentCount: Int
        let retainedCursorCount: Int
    }

    private let reader: IncrementalActivityJSONLReader
    private let classifier: ActivityClassifier
    private var pending: [String: PendingSafeSegment] = [:]

    private struct PendingSafeSegment: Sendable {
        var startedAt: Date
        var lastObservedAt: Date
        var classification: ActivityClassification
        var usageWeight: Double?
        var usageWeightPoisoned: Bool

        var evidence: ActivitySegmentEvidence {
            ActivitySegmentEvidence(
                provider: .claude,
                startedAt: startedAt,
                endedAt: max(startedAt, lastObservedAt),
                category: classification.category,
                confidence: classification.confidence,
                usageWeight: usageWeightPoisoned ? nil : usageWeight.flatMap {
                    $0.isFinite && $0 > 0 ? $0 : nil
                })
        }
    }

    /// Exists only during one `scan` call. `userText` is cleared as soon as
    /// the segment is converted to `PendingSafeSegment`.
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

        let root = home.appendingPathComponent(".claude/projects", isDirectory: true)
        let candidates = Self.candidateFiles(under: root, since: since)
        let candidateKeys = Set(candidates.map { Self.key(for: $0.url) })
        await reader.retainOnly(candidates.map(\.url))
        pending = pending.filter { candidateKeys.contains($0.key) }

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

            for line in result.lines {
                guard let record = try? decoder.decode(ClaudeActivityRecord.self, from: line)
                else {
                    batch.linesSkipped += 1
                    continue
                }

                switch record.payload {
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

                    // Invoke the classifier when the real user turn starts.
                    // A scan-local reclassification may add bounded tool names
                    // observed before this segment closes.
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

                case let .assistant(timestamp, usage, toolNames):
                    if var current = raw {
                        current.lastObservedAt = max(current.lastObservedAt, timestamp)
                        Self.absorb(usage, weight: &current.usageWeight,
                                    poisoned: &current.usageWeightPoisoned)
                        let remaining = ActivityAttributionLimits.maximumToolNamesPerSegment
                            - current.toolNames.count
                        if remaining > 0 {
                            current.toolNames.append(contentsOf: toolNames.prefix(remaining))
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
                append(classified.evidence, to: &batch,
                       emittedForFile: &emittedForFile)
            } else if let current = safe {
                pending[key] = current
                if safeWasUpdated {
                    append(current.evidence, to: &batch,
                           emittedForFile: &emittedForFile)
                }
            } else {
                pending.removeValue(forKey: key)
            }
        }

        return batch
    }

    func reset() async {
        pending.removeAll(keepingCapacity: false)
        await reader.reset()
    }

    /// Aggregate-only state used to prove retained adapter/reader state stays
    /// bounded without exposing paths, offsets, identities, or source content.
    func safeState() async -> SafeStateSummary {
        SafeStateSummary(pendingSegmentCount: pending.count,
                         retainedCursorCount: await reader.retainedCursorCount())
    }

    /// Claude tool names are permitted activity signals, but a hostile record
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

    private static func absorb(_ update: ClaudeUsageUpdate,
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
        for case let url as URL in walker where url.pathExtension == "jsonl" {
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

// MARK: - Minimal permitted Claude JSON shapes

private struct ClaudeActivityRecord: Decodable {
    enum Payload {
        case user(timestamp: Date, text: String)
        case assistant(timestamp: Date, usage: ClaudeUsageUpdate, toolNames: [String])
        case ignored
        case unsupported
    }

    let payload: Payload

    private enum CodingKeys: String, CodingKey {
        case type, timestamp, isMeta, isSidechain, message
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try? container.decode(String.self, forKey: .type)
        guard let isMeta = Self.controlFlag(.isMeta, in: container),
              let isSidechain = Self.controlFlag(.isSidechain, in: container)
        else {
            payload = .unsupported
            return
        }

        guard isMeta != true, isSidechain != true else {
            payload = .ignored
            return
        }
        guard type == "user" || type == "assistant" else {
            payload = .ignored
            return
        }
        guard let timestampText = try? container.decode(String.self, forKey: .timestamp),
              let timestamp = ISO8601.date(from: timestampText)
        else {
            payload = .unsupported
            return
        }

        if type == "user" {
            guard let message = try? container.decode(ClaudeActivityUserMessage.self,
                                                      forKey: .message),
                  let text = message.text
            else {
                payload = .unsupported
                return
            }
            payload = .user(timestamp: timestamp, text: text)
        } else {
            guard let message = try? container.decode(ClaudeActivityAssistantMessage.self,
                                                      forKey: .message)
            else {
                payload = .unsupported
                return
            }
            payload = .assistant(timestamp: timestamp,
                                 usage: message.usage,
                                 toolNames: message.toolNames)
        }
    }

    private static func controlFlag(
        _ key: CodingKeys, in container: KeyedDecodingContainer<CodingKeys>
    ) -> Bool? {
        guard container.contains(key) else { return false }
        return try? container.decode(Bool.self, forKey: key)
    }
}

private struct ClaudeActivityUserMessage: Decodable {
    let text: String?

    /// Claude Code can encode hook and command payloads as ordinary-looking
    /// user content. These established local prefixes are control records,
    /// not a real user turn, even when an older record omits `isMeta`.
    private static let injectedPrefixes = [
        "<system-reminder", "<command-name", "<command-message", "<command-args",
        "<local-command-", "[Image:", "Caveat:",
    ]

    private enum CodingKeys: String, CodingKey { case content }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let plain = try? container.decode(String.self, forKey: .content) {
            text = Self.bounded(plain)
            return
        }
        guard let blocks = try? container.decode([TextBlock].self, forKey: .content)
        else {
            text = nil
            return
        }

        var joined = ""
        for block in blocks {
            guard let part = block.text, !part.isEmpty else { continue }
            let separator = joined.isEmpty ? "" : "\n"
            let remaining = ActivityAttributionLimits.maximumUserTextCharacters - joined.count
            guard remaining > separator.count else { break }
            joined += separator
            joined += String(part.prefix(remaining - separator.count))
            if joined.count >= ActivityAttributionLimits.maximumUserTextCharacters { break }
        }
        text = joined.isEmpty ? nil : joined
    }

    private static func bounded(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !injectedPrefixes.contains(where: trimmed.hasPrefix)
        else { return nil }
        return String(trimmed.prefix(ActivityAttributionLimits.maximumUserTextCharacters))
    }

    private struct TextBlock: Decodable {
        let text: String?

        private enum CodingKeys: String, CodingKey { case type, text }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard (try? container.decode(String.self, forKey: .type)) == "text",
                  let value = try? container.decode(String.self, forKey: .text)
            else {
                text = nil
                return
            }
            text = ClaudeActivityUserMessage.bounded(value)
        }
    }
}

private struct ClaudeActivityAssistantMessage: Decodable {
    let usage: ClaudeUsageUpdate
    let toolNames: [String]

    private enum CodingKeys: String, CodingKey { case usage, content }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        usage = (try? container.decode(Usage.self, forKey: .usage))?.update ?? .none
        let blocks = (try? container.decode([ToolBlock].self, forKey: .content)) ?? []
        toolNames = Array(blocks.compactMap(\.name)
            .prefix(ActivityAttributionLimits.maximumToolNamesPerSegment))
    }

    private struct ToolBlock: Decodable {
        let name: String?

        private enum CodingKeys: String, CodingKey { case type, name }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard (try? container.decode(String.self, forKey: .type)) == "tool_use",
                  let value = try? container.decode(String.self, forKey: .name)
            else {
                name = nil
                return
            }
            name = ClaudeActivityEvidenceSource.boundedToolName(value)
        }
    }

    private struct Usage: Decodable {
        let update: ClaudeUsageUpdate

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case cacheCreationInputTokens = "cache_creation_input_tokens"
            case cacheReadInputTokens = "cache_read_input_tokens"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let values = CodingKeys.allCases.compactMap { key -> Double? in
                guard container.contains(key),
                      let value = try? container.decode(Double.self, forKey: key),
                      value.isFinite, value >= 0
                else { return nil }
                return value
            }
            guard !values.isEmpty else {
                update = .none
                return
            }
            let sum = values.reduce(0, +)
            update = sum.isFinite ? .value(sum) : .overflow
        }
    }
}

private enum ClaudeUsageUpdate {
    case none
    case value(Double)
    case overflow
}
