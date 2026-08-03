import Foundation

/// One entry in a Gemini CLI session log.
struct GeminiLogEntry: Decodable, Equatable, Sendable {
    let type: String?
    let timestamp: String?
}

/// Gemini publishes no quota at all, so this counts today's requests from the
/// CLI's local logs against a cap the user tells us. Every number it produces is
/// explicitly approximate, and it is never offered as the provider to switch to.
struct GeminiProvider: UsageProvider {

    let id = ProviderID.gemini

    var temporaryDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".gemini/tmp")
    /// The user's own plan limit; there is nothing to ask Google for.
    var dailyCap = SettingsStore.defaultGeminiDailyCap
    var calendar = Calendar.current

    static let label = "~day"

    /// Requests made on `localDay` ("yyyy-MM-dd"), across every session log.
    static func countRequests(logs: [[GeminiLogEntry]], localDay: String) -> Int {
        logs.reduce(0) { total, entries in
            total + entries.count { entry in
                entry.type == "user" && (entry.timestamp?.hasPrefix(localDay) ?? false)
            }
        }
    }

    /// The approximate day window. `cap` is the user's own plan limit.
    static func window(requestCount: Int, cap: Int, now: Date,
                       calendar: Calendar = .current) -> UsageWindow {
        let usable = max(1, cap)
        return UsageWindow(
            label: label,
            usedPercent: min(100, Double(requestCount) / Double(usable) * 100),
            resetsAt: nextLocalMidnight(after: now, calendar: calendar),
            approximate: true
        )
    }

    static func detail(requestCount: Int, cap: Int) -> String {
        "~\(requestCount)/\(cap) reqs today (approx)"
    }

    /// Gemini's day rolls over at local midnight.
    ///
    /// Asking the calendar for the next midnight rather than adding 24 hours
    /// keeps this right across daylight-saving changes.
    static func nextLocalMidnight(after now: Date, calendar: Calendar = .current) -> Date? {
        calendar.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0, second: 0),
                          matchingPolicy: .nextTime)
    }

    /// The local day as the log timestamps spell it.
    static func localDay(for now: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", components.year ?? 0,
                      components.month ?? 0, components.day ?? 0)
    }

    // MARK: - UsageProvider

    func detect() async -> ConnectionState {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: temporaryDirectory.path,
                                                    isDirectory: &isDirectory)
        return exists && isDirectory.boolValue ? .connected : .notInstalled
    }

    func fetchUsage(now: Date) async throws -> UsageSnapshot {
        guard await detect() == .connected else {
            throw ProviderError.notInstalled("gemini CLI not found")
        }
        let count = Self.countRequests(logs: readLogs(),
                                       localDay: Self.localDay(for: now,
                                                               calendar: calendar))
        return UsageSnapshot(
            provider: id,
            windows: [Self.window(requestCount: count, cap: dailyCap, now: now,
                                  calendar: calendar)],
            status: .ok,
            detail: Self.detail(requestCount: count, cap: dailyCap),
            fetchedAt: now)
    }

    /// Every session's `logs.json`. A log this build cannot read is skipped
    /// rather than failing the whole count.
    func readLogs() -> [[GeminiLogEntry]] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: temporaryDirectory, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])) ?? []
        return contents.compactMap { directory in
            let file = directory.appendingPathComponent("logs.json")
            guard let data = try? Data(contentsOf: file) else { return nil }
            return try? JSONDecoder().decode([GeminiLogEntry].self, from: data)
        }
    }
}
