import Foundation

/// The subscription report, formatted for display.
///
/// No price is ever guessed or fetched: a row shows money only if the user
/// entered a plan price themselves.
struct SubscriptionReportPresentation: Equatable {

    struct Row: Equatable, Identifiable {
        let provider: ProviderID
        let label: String
        let periodCount: Int
        let peakText: String
        let averageText: String
        let verdict: SubscriptionVerdict
        let verdictText: String
        /// "Max 20x · $200.00/mo", or nil when no plan is configured.
        let planText: String?
        /// Stated only for a cancellation — the one verdict whose saving needs
        /// no guess about what a cheaper plan would cost.
        let savingText: String?

        var id: ProviderID { provider }
        var needsMoreData: Bool { verdict == .unknown }
    }

    let rows: [Row]
    /// Shown when no prices are configured at all.
    let priceHint: String?

    init(rows sourceRows: [SubscriptionRow]) {
        rows = sourceRows.map(Self.row(from:))
        priceHint = sourceRows.contains { $0.monthlyCost != nil }
            ? nil
            : "Add your plan prices in Settings to see what each one costs you."
    }

    private static func row(from source: SubscriptionRow) -> Row {
        let verdictText: String
        switch source.verdict {
        case .unknown:
            let periods = source.periods
            verdictText = periods == 1
                ? "Not enough data — 1 completed period"
                : "Not enough data — \(periods) completed periods"
        case .cancel: verdictText = "Barely used — consider cancelling"
        case .downgrade: verdictText = "Under-used — a smaller plan would do"
        case .keep: verdictText = "Well matched — keep it"
        case .upgrade: verdictText = "Hitting the ceiling — consider upgrading"
        }

        var planText: String?
        if let cost = source.monthlyCost {
            let price = money(cost, currency: source.currency)
            planText = [source.plan, "\(price)/mo"].compactMap { $0 }
                .joined(separator: " · ")
        } else if let plan = source.plan {
            planText = plan
        }

        var savingText: String?
        if source.verdict == .cancel, let saving = source.saving {
            savingText = "Cancelling saves \(money(saving, currency: source.currency))/mo"
        }

        return Row(provider: source.provider,
                   label: source.label,
                   periodCount: source.periods,
                   peakText: percent(source.peak),
                   averageText: percent(source.average),
                   verdict: source.verdict,
                   verdictText: verdictText,
                   planText: planText,
                   savingText: savingText)
    }

    static func percent(_ value: Double?) -> String {
        guard let value else { return "—" }
        return "\(Int(Statistics.roundHalfToEven(value)))%"
    }

    /// Formats in the currency the user configured, falling back to the plain
    /// number rather than inventing a symbol.
    static func money(_ amount: Decimal, currency: String?) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency ?? Locale.current.currency?.identifier ?? "USD"
        return formatter.string(from: amount as NSDecimalNumber)
            ?? "\(amount) \(currency ?? "")".trimmingCharacters(in: .whitespaces)
    }
}

/// Usage history shaped for a chart.
struct HistorySeries: Equatable {

    struct Point: Equatable {
        let date: Date
        let percent: Double
    }

    /// One unbroken run within a single billing period.
    struct Segment: Equatable, Identifiable {
        let id: Int
        let points: [Point]
    }

    let segments: [Segment]

    /// Splits at every reset so the chart never draws a line plunging from 90%
    /// to 0% across a period boundary.
    init(samples: [ActivitySample]) {
        let ordered = samples.sorted { $0.timestamp < $1.timestamp }
        var segments: [Segment] = []
        var current: [Point] = []

        for (index, sample) in ordered.enumerated() {
            if index > 0, Self.isReset(from: ordered[index - 1], to: sample) {
                if !current.isEmpty {
                    segments.append(Segment(id: segments.count, points: current))
                }
                current = []
            }
            current.append(Point(date: sample.timestamp, percent: sample.usedPercent))
        }
        if !current.isEmpty {
            segments.append(Segment(id: segments.count, points: current))
        }
        self.segments = segments
    }

    /// The same rule the forecaster uses, so the chart and the forecast never
    /// disagree about where a period began.
    private static func isReset(from previous: ActivitySample,
                                to current: ActivitySample) -> Bool {
        if current.usedPercent < previous.usedPercent - ForecastEngine.resetDrop {
            return true
        }
        if let before = previous.resetsAt, let after = current.resetsAt {
            return after.timeIntervalSince(before) > ForecastEngine.resetAdvance
        }
        return false
    }

    var pointCount: Int { segments.reduce(0) { $0 + $1.points.count } }
    var isEmpty: Bool { segments.isEmpty }

    /// Highest reading in the window, for the chart's headline.
    var peak: Double? { segments.flatMap(\.points).map(\.percent).max() }
}
