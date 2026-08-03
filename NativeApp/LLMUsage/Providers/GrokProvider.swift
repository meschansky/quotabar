import Foundation

/// Grok's weekly credit usage, from the CLI's own local billing log — xAI's API
/// exposes none.
struct GrokProvider: UsageProvider {

    let id = ProviderID.grok

    var logFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".grok/logs/unified.jsonl")
    /// This log grows without bound, so only its tail is read.
    var maximumBytes = 1_000_000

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

    // MARK: - UsageProvider

    func detect() async -> ConnectionState {
        FileManager.default.fileExists(atPath: logFile.path) ? .connected : .notInstalled
    }

    func fetchUsage(now: Date) async throws -> UsageSnapshot {
        guard FileManager.default.fileExists(atPath: logFile.path) else {
            throw ProviderError.notInstalled("grok CLI not found")
        }
        let snapshot = try Self.parseBilling(lines: try readTail())

        var detail = ""
        if let recordedAt = snapshot.recordedAt {
            let age = now.timeIntervalSince(recordedAt)
            if age > 3_600 {
                detail = "as of \(UsageCoordinator.shortDuration(age)) ago"
            }
        }
        return UsageSnapshot(provider: id, windows: snapshot.windows, status: .ok,
                             detail: detail, fetchedAt: now)
    }

    /// The last `maximumBytes` of the log, split into lines.
    ///
    /// The first line is likely cut mid-record; the parser skips anything it
    /// cannot read, so that costs nothing.
    func readTail() throws -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: logFile) else {
            throw ProviderError.unavailable("grok log could not be read")
        }
        defer { try? handle.close() }

        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(maximumBytes) ? size - UInt64(maximumBytes) : 0
        try? handle.seek(toOffset: start)
        let data = handle.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n").map(String.init)
    }
}
