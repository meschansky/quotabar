import Foundation

/// Grok's weekly credit usage, from the CLI's own local billing log — xAI's API
/// exposes none.
struct GrokProvider {

    /// The log line that carries the credit config.
    static let billingMarker = "billing: fetched credits config"

    struct BillingSnapshot: Equatable {
        let windows: [UsageWindow]
        let recordedAt: Date?
    }

    /// The newest billing line in the log.
    ///
    /// The string match runs before any JSON parsing because this log is large
    /// and almost every line is something else.
    static func parseBilling(lines: [String]) throws -> BillingSnapshot {
        for line in lines.reversed() where line.contains(billingMarker) {
            guard let data = line.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data),
                  let object = root as? [String: Any],
                  let context = object["ctx"] as? [String: Any],
                  let config = context["config"] as? [String: Any],
                  let percent = config["creditUsagePercent"] as? NSNumber
            else { continue }

            let period = config["currentPeriod"] as? [String: Any] ?? [:]
            let type = period["type"].map { String(describing: $0) } ?? ""
            let label = type.contains("WEEKLY") ? "week" : "quota"
            let resetsAt = (period["end"] as? String).flatMap(ISO8601.date(from:))

            return BillingSnapshot(
                windows: [UsageWindow(label: label, usedPercent: percent.doubleValue,
                                      resetsAt: resetsAt, approximate: false)],
                recordedAt: (object["ts"] as? String).flatMap(ISO8601.date(from:))
            )
        }
        throw ProviderError.invalidPayload("no billing info in grok logs (run grok once)")
    }
}
