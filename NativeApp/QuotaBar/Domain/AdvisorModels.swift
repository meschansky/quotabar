import Foundation

// Values produced by the forecasting and capacity engines. Every field the
// Python implementation computes is represented here as data; the rendered
// sentences ("Use Codex now …") belong to the presentation layer, not here.

/// Whether a window survives to its reset at the current pace.
enum ForecastState: String, Codable, Sendable {
    case gathering = "GATHERING"
    case safe = "SAFE"
    case tight = "TIGHT"
    case unsafe = "UNSAFE"
}

/// A burn-rate forecast for one window. Durations are seconds from "now".
struct UsageForecast: Codable, Equatable, Sendable {
    let label: String
    let usedPercent: Double
    /// Percent of the window consumed per hour, or nil while still learning.
    let rate: Double?
    let resetsAt: Date?
    let state: ForecastState
    /// Seconds until the window is exhausted at `rate`.
    let emptyIn: TimeInterval?
    let resetIn: TimeInterval?
    /// Percentage expected to be left over at reset, when safe.
    let sparePercent: Double?
    /// How long before the reset the window runs dry, when unsafe.
    let leadTime: TimeInterval?
    /// The fastest pace that would still last to the reset.
    let safeRate: Double?

    enum CodingKeys: String, CodingKey {
        case label
        case usedPercent = "used_pct"
        case rate
        case resetsAt = "resets_at"
        case state
        case emptyIn = "empty_in"
        case resetIn = "reset_in"
        case sparePercent = "spare_pct"
        case leadTime = "lead_time"
        case safeRate = "safe_rate"
    }

    /// Where this window lands at reset if the current pace holds — the
    /// capacity bar's translucent ghost. Nil when there is no measured pace to
    /// project from, so an inferred number never grows a forecast it cannot
    /// support.
    var projectedPercent: Double? {
        guard let rate, let resetIn, resetIn > 0, state != .gathering else {
            return nil
        }
        return min(100, usedPercent + rate * resetIn / 3600)
    }
}

/// The three task lengths the advisor answers for, learned from the user's own
/// session durations at these percentiles.
enum TaskSize: String, Codable, CaseIterable, Sendable {
    case quickFix = "quick fix"
    case feature
    case longRun = "long run"

    var percentile: Double {
        switch self {
        case .quickFix: 25
        case .feature: 50
        case .longRun: 90
        }
    }
}

extension TaskSize: CodingKeyRepresentable {
    var codingKey: any CodingKey { AnyStringKey(rawValue) }

    init?<Key: CodingKey>(codingKey: Key) {
        self.init(rawValue: codingKey.stringValue)
    }
}

/// Whether a task fits — tri-state, because an unmeasured provider is unknown
/// rather than unready.
enum Readiness: Equatable, Sendable {
    case ready
    case notReady
    case unknown

    init(_ fits: Bool?) {
        switch fits {
        case .some(true): self = .ready
        case .some(false): self = .notReady
        case .none: self = .unknown
        }
    }
}

extension Readiness: Codable {
    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        self.init(c.decodeNil() ? nil : try c.decode(Bool.self))
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .ready: try c.encode(true)
        case .notReady: try c.encode(false)
        case .unknown: try c.encodeNil()
        }
    }
}

/// A provider ordered by how many hours of the user's typical work it still has.
struct RankedProvider: Codable, Equatable, Sendable {
    let provider: ProviderID
    /// Hours of typical work left in the tightest window.
    let capacityHours: Double
    /// The provider's own numbers are estimates (Gemini).
    let approximate: Bool
    /// This user's rate for the provider is unmeasured, so a general rate was used.
    let estimated: Bool

    enum CodingKeys: String, CodingKey {
        case provider = "name"
        case capacityHours = "capacity"
        case approximate = "approx"
        case estimated
    }
}

/// How the current pace compares with the pace that would last to the reset.
enum PaceNote: Equatable, Sendable {
    case overSafePace(percentOver: Int)
    case atSafePace
    case wellWithinPace
}

/// What the user pays a provider. Prices are never fetched or guessed — this
/// comes only from what the user entered (or from their `plans.json`).
struct SubscriptionPlan: Codable, Equatable, Sendable {
    let name: String?
    let monthlyCost: Decimal?
    /// ISO 4217, e.g. "USD".
    let currency: String?
    /// When the user says this plan renews. Never inferred, and never assumed
    /// to recur — a renewal QuotaBar guessed would be a date to act on that
    /// nobody chose. Optional, so records written before this field existed
    /// decode unchanged.
    let renewalDate: Date?

    /// What a price with no currency beside it means.
    ///
    /// Deliberately a constant rather than `Locale.current.currency`: these
    /// plans are billed in dollars wherever the Mac happens to be, and
    /// inferring the region's currency would put the wrong symbol in front of
    /// a real number. A user paying in something else can still say so.
    static let defaultCurrency = "USD"

    enum CodingKeys: String, CodingKey {
        case name = "plan"
        case monthlyCost = "monthly_cost"
        case currency
        case renewalDate = "renewal_date"
    }

    init(name: String?, monthlyCost: Decimal?, currency: String?,
         renewalDate: Date? = nil) {
        self.name = name
        self.monthlyCost = monthlyCost
        self.currency = currency
        self.renewalDate = renewalDate
    }
}

/// Whether a subscription earns its price, from completed billing periods.
enum SubscriptionVerdict: String, Codable, Sendable {
    case unknown, cancel, downgrade, keep, upgrade
}

/// One provider's line in the subscription report.
struct SubscriptionRow: Codable, Equatable, Sendable {
    let provider: ProviderID
    /// The billing-relevant window this verdict is based on.
    let label: String
    let periods: Int
    let peak: Double?
    let average: Double?
    let verdict: SubscriptionVerdict
    let plan: String?
    let monthlyCost: Decimal?
    let currency: String?
    /// Stated only for a cancellation, the one verdict whose saving needs no
    /// guess about what a cheaper plan would cost.
    let saving: Decimal?

    enum CodingKeys: String, CodingKey {
        case provider, label, periods, peak, verdict, plan, currency, saving
        case average = "avg"
        case monthlyCost = "monthly_cost"
    }
}

/// A billing period that has ended, kept for the subscription verdict long
/// after its raw samples expire.
struct CompletedPeriod: Codable, Equatable, Sendable {
    let end: Date?
    let peak: Double
}

/// Peak-usage tracking for one provider/window across billing periods.
struct PeriodTracker: Codable, Equatable, Sendable {
    var currentEnd: Date?
    var currentPeak: Double
    var done: [CompletedPeriod]

    enum CodingKeys: String, CodingKey {
        case currentEnd = "cur_end"
        case currentPeak = "cur_peak"
        case done
    }

    init(currentEnd: Date? = nil, currentPeak: Double = 0, done: [CompletedPeriod] = []) {
        self.currentEnd = currentEnd
        self.currentPeak = currentPeak
        self.done = done
    }
}

/// Everything the menu bar and dashboard need, computed once per refresh.
struct AdvisorSummary: Equatable, Sendable {
    /// Measured percent-per-hour while working, per provider and window.
    /// A nil value means that window has not been measured yet.
    var rates: [ProviderID: [String: Double?]] = [:]
    /// Learned session lengths, or nil until there are enough sessions.
    var taskSizes: [TaskSize: Double]?
    var ranked: [RankedProvider] = []
    var readiness: [ProviderID: [TaskSize: Readiness]] = [:]
    var pace: [ProviderID: PaceNote] = [:]
    var subscriptions: [SubscriptionRow] = []

    var recommended: RankedProvider? { ranked.first }
    var fallback: RankedProvider? { ranked.dropFirst().first }
    /// Readiness for the provider currently recommended.
    var recommendedReadiness: [TaskSize: Readiness] {
        recommended.flatMap { readiness[$0.provider] } ?? [:]
    }
}
