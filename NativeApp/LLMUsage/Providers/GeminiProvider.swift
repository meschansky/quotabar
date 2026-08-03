import Foundation

/// One entry in a Gemini CLI session log.
struct GeminiLogEntry: Decodable, Equatable, Sendable {
    let type: String?
    let timestamp: String?
}

/// Gemini publishes no quota at all, so this counts today's requests from the
/// CLI's local logs against a cap the user tells us. Every number it produces is
/// explicitly approximate, and it is never offered as the provider to switch to.
struct GeminiProvider {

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
}
