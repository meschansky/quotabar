import Foundation

/// Codex's usage, from the rate-limit snapshots its CLI writes into each
/// session's rollout log. There is no endpoint to ask.
struct CodexProvider {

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
}
