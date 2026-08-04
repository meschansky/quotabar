import Foundation

/// A `CodingKey` built from an arbitrary string, for dictionary keys that are
/// not known at compile time.
struct AnyStringKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { nil }
}

/// Why a provider's numbers look the way they do.
///
/// Raw values match the spellings already present in `~/.cache/llm-usage/state.json`.
enum ProviderStatus: String, Codable, Sendable {
    case ok
    case stale
    case notConnected = "not_connected"
    case error
}

/// One quota window — Claude's rolling 5 hours, a weekly allowance, and so on.
struct UsageWindow: Codable, Equatable, Identifiable, Sendable {
    let label: String
    let usedPercent: Double
    let resetsAt: Date?
    /// True when the percentage is inferred rather than reported by the vendor.
    let approximate: Bool

    var id: String {
        "\(label)|\(resetsAt?.timeIntervalSince1970.rounded() ?? 0)"
    }

    /// The shared spoken title used by reset rows, provider detail, and alerts.
    var spokenName: String { Self.spokenName(for: label) }

    static func spokenName(for label: String) -> String {
        switch label {
        case "5h": "5-hour window"
        case "week": "weekly window"
        case "opus": "Opus window"
        case "~day": "daily window"
        default: "\(label) window"
        }
    }

    enum CodingKeys: String, CodingKey {
        case label
        case usedPercent = "used_pct"
        case resetsAt = "resets_at"
        case approximate
    }

    init(label: String, usedPercent: Double, resetsAt: Date?, approximate: Bool) {
        self.label = label
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.approximate = approximate
    }
}

extension UsageWindow {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let label = try c.decode(String.self, forKey: .label)
        self.init(
            label: label,
            usedPercent: try c.decode(Double.self, forKey: .usedPercent),
            resetsAt: try c.decodeIfPresent(Date.self, forKey: .resetsAt),
            // Records written by the Python implementation carry no flag; there
            // a leading "~" on the label is what marks a window approximate.
            approximate: try c.decodeIfPresent(Bool.self, forKey: .approximate)
                ?? label.hasPrefix("~")
        )
    }
}

/// One provider's usage as of a single fetch.
struct UsageSnapshot: Codable, Equatable, Identifiable, Sendable {
    let provider: ProviderID
    let windows: [UsageWindow]
    let status: ProviderStatus
    let detail: String
    let fetchedAt: Date

    var id: ProviderID { provider }

    enum CodingKeys: String, CodingKey {
        case provider = "name"
        case windows, status, detail
        case fetchedAt = "fetched_at"
    }

    init(provider: ProviderID, windows: [UsageWindow], status: ProviderStatus,
         detail: String = "", fetchedAt: Date) {
        self.provider = provider
        self.windows = windows
        self.status = status
        self.detail = detail
        self.fetchedAt = fetchedAt
    }
}

extension UsageSnapshot {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            provider: try c.decode(ProviderID.self, forKey: .provider),
            windows: try c.decodeIfPresent([UsageWindow].self, forKey: .windows) ?? [],
            status: try c.decode(ProviderStatus.self, forKey: .status),
            detail: try c.decodeIfPresent(String.self, forKey: .detail) ?? "",
            // Legacy provider records carry no fetch time of their own — it lives
            // on the cache entry that wraps them. Undated means indefinitely old.
            fetchedAt: try c.decodeIfPresent(Date.self, forKey: .fetchedAt) ?? .distantPast
        )
    }

    func window(labelled label: String) -> UsageWindow? {
        windows.first { $0.label == label }
    }

    var isApproximate: Bool { windows.contains(where: \.approximate) }

    /// Only `ok` and `stale` providers contribute usage, history and forecasts.
    var hasUsableUsage: Bool {
        (status == .ok || status == .stale) && !windows.isEmpty
    }

    /// How long ago this data was fetched, for the "stale 12m" label.
    func age(at now: Date) -> TimeInterval { now.timeIntervalSince(fetchedAt) }
}

/// One window's reading at one moment — the unit of the history log.
struct ActivitySample: Codable, Equatable, Sendable {
    let timestamp: Date
    let provider: ProviderID
    let label: String
    let usedPercent: Double
    let resetsAt: Date?

    enum CodingKeys: String, CodingKey {
        case timestamp = "ts"
        case provider, label
        case usedPercent = "used_pct"
        case resetsAt = "resets_at"
    }
}

extension UsageSnapshot {
    /// The samples this snapshot contributes to the history log.
    func samples() -> [ActivitySample] {
        guard hasUsableUsage else { return [] }
        return windows.map {
            ActivitySample(timestamp: fetchedAt, provider: provider, label: $0.label,
                           usedPercent: $0.usedPercent, resetsAt: $0.resetsAt)
        }
    }
}

extension JSONDecoder {
    /// Reads the on-disk format the Python implementation already writes:
    /// every timestamp is epoch seconds.
    static var llmUsage: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}

extension JSONEncoder {
    static var llmUsage: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }
}
