import Foundation

/// Claude Code's usage, from the account's own usage endpoint.
struct ClaudeProvider {

    /// Response key to window label, in display order.
    static let windowKeys: [(key: String, label: String)] = [
        ("five_hour", "5h"), ("seven_day", "week"), ("seven_day_opus", "opus"),
    ]

    /// Windows from a usage response. Unknown keys are ignored so a new window
    /// appearing server-side cannot break the ones we do understand.
    static func parseUsage(data: Data) throws -> [UsageWindow] {
        guard let root = try? JSONSerialization.jsonObject(with: data),
              let object = root as? [String: Any] else {
            throw ProviderError.invalidPayload("usage response was not an object")
        }

        let windows = windowKeys.compactMap { key, label -> UsageWindow? in
            guard let window = object[key] as? [String: Any],
                  let utilization = window["utilization"] as? NSNumber else { return nil }
            let resetsAt = (window["resets_at"] as? String).flatMap(ISO8601.date(from:))
            return UsageWindow(label: label, usedPercent: utilization.doubleValue,
                               resetsAt: resetsAt, approximate: false)
        }

        guard !windows.isEmpty else {
            throw ProviderError.invalidPayload("usage response format changed")
        }
        return windows
    }
}
