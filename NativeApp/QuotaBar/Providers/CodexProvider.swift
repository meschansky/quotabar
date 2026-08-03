import Foundation

/// Codex's usage, from the rate-limit snapshots its CLI writes into each
/// session's rollout log. There is no endpoint to ask.
struct CodexProvider: UsageProvider {

    let id = ProviderID.codex

    var sessionsDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".codex/sessions")
    /// Only the newest few logs are worth opening; older ones cannot hold a
    /// newer snapshot.
    var filesToInspect = 5

    /// A rate-limit snapshot and when the session recorded it.
    struct SessionSnapshot: Equatable {
        let windows: [UsageWindow]
        /// When Codex last wrote this, which is how "as of 2h ago" is derived.
        let recordedAt: Date?
    }

    static func windowLabel(minutes: Int) -> String {
        switch minutes {
        case 10_080: "week"
        case 300: "5h"
        default: minutes >= 60 ? "\(minutes / 60)h" : "\(minutes)m"
        }
    }

    /// The newest usable snapshot in a rollout log.
    ///
    /// Lines are scanned newest-first and anything unparseable is skipped: these
    /// logs interleave many event types and are routinely truncated mid-write.
    static func parseSession(lines: [String]) throws -> SessionSnapshot {
        for line in lines.reversed() {
            guard let data = line.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data),
                  let object = root as? [String: Any],
                  let payload = object["payload"] as? [String: Any],
                  let rateLimits = payload["rate_limits"] as? [String: Any]
            else { continue }

            let windows = ["primary", "secondary"].compactMap { key -> UsageWindow? in
                guard let window = rateLimits[key] as? [String: Any],
                      let used = window["used_percent"] as? NSNumber else { return nil }
                let minutes = (window["window_minutes"] as? NSNumber)?.intValue ?? 0
                let resetsAt = (window["resets_at"] as? NSNumber)
                    .map { Date(timeIntervalSince1970: $0.doubleValue) }
                return UsageWindow(label: windowLabel(minutes: minutes),
                                   usedPercent: used.doubleValue,
                                   resetsAt: resetsAt, approximate: false)
            }

            if !windows.isEmpty {
                let recordedAt = (object["timestamp"] as? String)
                    .flatMap(ISO8601.date(from:))
                return SessionSnapshot(windows: windows, recordedAt: recordedAt)
            }
        }
        throw ProviderError.invalidPayload("no rate-limit snapshot in recent sessions")
    }

    // MARK: - UsageProvider

    func detect() async -> ConnectionState {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: sessionsDirectory.path,
                                                    isDirectory: &isDirectory)
        return exists && isDirectory.boolValue ? .connected : .notInstalled
    }

    func fetchUsage(now: Date) async throws -> UsageSnapshot {
        guard await detect() == .connected else {
            throw ProviderError.notInstalled("codex CLI not found")
        }
        for file in rolloutFiles() {
            guard let data = try? Data(contentsOf: file) else { continue }
            // Rollout logs can contain invalid UTF-8 from interrupted writes;
            // replace rather than reject, as the reference implementation does.
            let text = String(decoding: data, as: UTF8.self)
            guard let snapshot = try? Self.parseSession(
                lines: text.split(separator: "\n").map(String.init)) else { continue }

            var detail = ""
            if let recordedAt = snapshot.recordedAt {
                let age = now.timeIntervalSince(recordedAt)
                if age > 3_600 {
                    detail = "as of \(UsageCoordinator.shortDuration(age)) ago"
                }
            }
            return UsageSnapshot(provider: id, windows: snapshot.windows,
                                 status: .ok, detail: detail, fetchedAt: now)
        }
        throw ProviderError.unavailable("no rate-limit snapshot in recent sessions")
    }

    /// `sessions/*/*/*/rollout-*.jsonl`, newest first.
    func rolloutFiles() -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(
            at: sessionsDirectory, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]) else { return [] }

        var found: [(url: URL, modified: Date)] = []
        for case let url as URL in walker {
            let name = url.lastPathComponent
            guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl") else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            found.append((url, values?.contentModificationDate ?? .distantPast))
        }
        return found.sorted { $0.modified > $1.modified }
            .prefix(filesToInspect).map(\.url)
    }
}
