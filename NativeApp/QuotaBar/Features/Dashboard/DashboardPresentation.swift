import Foundation

/// The subscription report, formatted for display.
///
/// No price is ever guessed or fetched: a row shows money only if the user
/// entered a plan price themselves.
struct SubscriptionReportPresentation: Equatable, Sendable {

    struct Row: Equatable, Identifiable, Sendable {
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
        /// The table gives plan and price their own columns, so neither can be
        /// mistaken for part of the other. Both nil unless the user typed them.
        let planName: String?
        let priceText: String?
        /// "71 / 92%", or "—" when this provider has no measured period.
        let utilisationText: String
        /// Bar geometry for the utilisation column; nil rather than zero, so an
        /// unmeasured provider draws nothing instead of a full-width nothing.
        let averagePercent: Double?
        let peakPercent: Double?
        let verdictChip: String
        let verdictTint: RGB
        /// The one-line reason under the chip.
        let verdictNote: String
        /// Peak of each completed billing period, oldest first — the history
        /// column's bars. Empty until a period completes; never padded with
        /// zeroes, which would read as measured quiet periods.
        let periodPeaks: [Double]

        var id: ProviderID { provider }
        var needsMoreData: Bool { verdict == .unknown }
    }

    let rows: [Row]
    /// Shown when no prices are configured at all.
    let priceHint: String?
    let totalMonthlyText: String?
    let planCountText: String?
    /// "$1,800.00/yr · 3 plans" — the same total, at the scale a cancellation
    /// decision is actually made on.
    let annualText: String?
    let averageUtilisationText: String?
    /// Names what the average was taken over, so it is never read as covering
    /// plans it excluded.
    let averageUtilisationBasis: String
    /// Monthly spend per point of utilisation actually used — nil unless both
    /// a total and a measured average exist to divide.
    let effectiveCostText: String?
    let recoverableText: String?
    let recoverableAnnualText: String?
    let recoverableNote: String?
    let spendSegments: [OverviewPresentation.SpendSegment]

    init(rows sourceRows: [SubscriptionRow],
         periodPeaks: [ProviderID: [Double]] = [:],
         localCurrency: String = SubscriptionPlan.defaultCurrency) {
        let localCurrency = Self.normalizedCurrency(localCurrency)
        rows = sourceRows.map {
            Self.row(from: $0, localCurrency: localCurrency,
                     periodPeaks: periodPeaks[$0.provider] ?? [])
        }
        let priced = sourceRows.compactMap { row -> (Decimal, String)? in
            row.monthlyCost.map {
                ($0, Self.effectiveCurrency(row.currency, local: localCurrency))
            }
        }
        priceHint = priced.isEmpty
            ? "Add your plan prices in Settings to see what each one costs you."
            : nil

        let currencies = Set(priced.map(\.1))
        var monthlyTotal: Decimal?
        if !priced.isEmpty, currencies.count <= 1 {
            let total = priced.reduce(Decimal.zero) { $0 + $1.0 }
            monthlyTotal = total
            totalMonthlyText = Self.money(total, currency: priced.first?.1)
            planCountText = priced.count == 1
                ? "/mo across 1 plan"
                : "/mo across \(priced.count) plans"
            annualText = Self.money(total * 12, currency: priced.first?.1)
                + "/yr · \(priced.count) plan\(priced.count == 1 ? "" : "s")"
            spendSegments = Self.segments(rows: sourceRows, total: total,
                                          localCurrency: localCurrency)
        } else {
            // Adding unlike currencies would invent a conversion rate.
            totalMonthlyText = nil
            planCountText = nil
            annualText = nil
            spendSegments = []
        }

        // The average is taken over the same plans the total is, so dividing
        // one by the other gives a figure the user can reproduce on screen.
        let pricedMeasured = sourceRows.compactMap { row -> Double? in
            row.monthlyCost == nil ? nil : row.average
        }
        let measured = pricedMeasured.isEmpty
            ? sourceRows.compactMap(\.average)
            : pricedMeasured
        averageUtilisationBasis = pricedMeasured.isEmpty
            ? "across measured plans" : "across priced plans"
        let average = measured.isEmpty
            ? nil : measured.reduce(0, +) / Double(measured.count)
        averageUtilisationText = average.map(Self.percent) ?? "—"

        if let monthlyTotal, let average, average > 0, !pricedMeasured.isEmpty {
            let perPoint = monthlyTotal
                / Decimal(Statistics.roundHalfToEven(average))
            effectiveCostText = Self.money(perPoint,
                                           currency: priced.first?.1)
        } else {
            effectiveCostText = nil
        }

        let recoverable = sourceRows.compactMap { row
            -> (ProviderID, Decimal, String)? in
            guard row.verdict == .cancel, let saving = row.saving, saving > 0 else {
                return nil
            }
            return (row.provider, saving,
                    Self.effectiveCurrency(row.currency, local: localCurrency))
        }.sorted {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            let lhs = ProviderCatalog.priority(for: $0.0)
            let rhs = ProviderCatalog.priority(for: $1.0)
            return lhs < rhs
        }

        let recoverableCurrencies = Set(recoverable.map(\.2))
        if !recoverable.isEmpty, recoverableCurrencies.count <= 1 {
            let total = recoverable.reduce(Decimal.zero) { $0 + $1.1 }
            recoverableText = "≈" + Self.money(total, currency: recoverable.first?.2)
            recoverableAnnualText = Self.money(total * 12,
                                               currency: recoverable.first?.2) + "/yr"
            recoverableNote = Self.recoverableNote(
                providers: recoverable.map(\.0))
        } else {
            recoverableText = nil
            recoverableAnnualText = nil
            recoverableNote = nil
        }
    }

    /// One slice per priced plan, largest first, so the stacked bar reads as a
    /// ranking rather than an arbitrary order.
    private static func segments(
        rows: [SubscriptionRow],
        total: Decimal,
        localCurrency: String
    ) -> [OverviewPresentation.SpendSegment] {
        guard total > 0 else { return [] }
        let divisor = NSDecimalNumber(decimal: total).doubleValue
        return rows.compactMap { row -> (SubscriptionRow, Decimal)? in
            row.monthlyCost.map { (row, $0) }
        }
        .sorted { $0.1 > $1.1 }
        .map { row, cost in
            OverviewPresentation.SpendSegment(
                provider: row.provider,
                fraction: NSDecimalNumber(decimal: cost).doubleValue / divisor,
                label: "\(row.provider.displayName) "
                    + money(cost, currency: effectiveCurrency(row.currency,
                                                              local: localCurrency)))
        }
    }

    private static func row(from source: SubscriptionRow,
                            localCurrency: String,
                            periodPeaks: [Double]) -> Row {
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
            let price = money(
                cost, currency: effectiveCurrency(source.currency,
                                                  local: localCurrency))
            planText = [source.plan, "\(price)/mo"].compactMap { $0 }
                .joined(separator: " · ")
        } else if let plan = source.plan {
            planText = plan
        }

        var savingText: String?
        if source.verdict == .cancel, let saving = source.saving {
            let currency = effectiveCurrency(source.currency, local: localCurrency)
            savingText = "Cancelling saves \(money(saving, currency: currency))/mo"
        }

        var priceText: String?
        if let cost = source.monthlyCost {
            priceText = money(cost,
                              currency: effectiveCurrency(source.currency,
                                                          local: localCurrency))
        }

        let utilisationText: String
        if let average = source.average, let peak = source.peak {
            utilisationText = "\(Int(Statistics.roundHalfToEven(average))) / "
                + "\(Int(Statistics.roundHalfToEven(peak)))%"
        } else {
            // Never "0 / 0%": an unmeasured provider has no utilisation to show.
            utilisationText = "—"
        }

        let (chip, tint) = chipAndTint(for: source.verdict)

        return Row(provider: source.provider,
                   label: source.label,
                   periodCount: source.periods,
                   peakText: percent(source.peak),
                   averageText: percent(source.average),
                   verdict: source.verdict,
                   verdictText: verdictText,
                   planText: planText,
                   savingText: savingText,
                   planName: source.plan,
                   priceText: priceText,
                   utilisationText: utilisationText,
                   averagePercent: source.average,
                   peakPercent: source.peak,
                   verdictChip: chip,
                   verdictTint: tint,
                   verdictNote: verdictNote(for: source,
                                            localCurrency: localCurrency),
                   periodPeaks: periodPeaks)
    }

    private static func chipAndTint(
        for verdict: SubscriptionVerdict
    ) -> (String, RGB) {
        switch verdict {
        case .keep: ("KEEP", Palette.ok)
        case .downgrade: ("DOWNGRADE", Palette.watch)
        case .cancel: ("CANCEL", Palette.over)
        case .upgrade: ("UPGRADE", Palette.over)
        case .unknown: ("NEEDS DATA", Palette.tertiary)
        }
    }

    /// The chip's one-line reason. Only a cancellation names a figure: what a
    /// smaller plan would cost is not something this app knows.
    private static func verdictNote(for source: SubscriptionRow,
                                    localCurrency: String) -> String {
        switch source.verdict {
        case .keep:
            return "Well matched"
        case .downgrade:
            return "A smaller plan would do"
        case .upgrade:
            return "Hitting the ceiling"
        case .cancel:
            guard let saving = source.saving else { return "Barely used" }
            let currency = effectiveCurrency(source.currency,
                                             local: localCurrency)
            return "Saves \(money(saving, currency: currency))/mo"
        case .unknown:
            return source.periods == 1
                ? "1 completed period"
                : "\(source.periods) completed periods"
        }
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
        // A nil *or blank* code would otherwise let NumberFormatter fall back
        // to the Mac's region, printing a real figure with the wrong symbol.
        let code = currency?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        formatter.currencyCode = code.isEmpty
            ? SubscriptionPlan.defaultCurrency : code
        return formatter.string(from: amount as NSDecimalNumber)
            ?? "\(amount) \(currency ?? "")".trimmingCharacters(in: .whitespaces)
    }

    private static func effectiveCurrency(_ currency: String?,
                                          local: String) -> String {
        guard let currency,
              !currency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return local }
        return normalizedCurrency(currency)
    }

    private static func normalizedCurrency(_ currency: String) -> String {
        let value = currency.trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        return value.isEmpty ? "USD" : value
    }

    private static func recoverableNote(providers: [ProviderID]) -> String? {
        guard !providers.isEmpty else { return nil }
        let names = providers.map(\.displayName)
        let subject: String
        switch names.count {
        case 1:
            subject = names[0]
        case 2:
            subject = names.joined(separator: " and ")
        default:
            subject = names.dropLast().joined(separator: ", ")
                + " and " + names.last!
        }
        return "\(subject) \(names.count == 1 ? "is" : "are") barely used"
    }
}

/// Usage history shaped for a chart.
struct HistorySeries: Equatable, Sendable {

    struct Point: Equatable, Sendable {
        let date: Date
        let percent: Double
    }

    /// One unbroken run within a single billing period.
    struct Segment: Equatable, Identifiable, Sendable {
        let id: Int
        let points: [Point]
    }

    let segments: [Segment]

    /// Splits at every reset so the chart never draws a line plunging from 90%
    /// to 0% across a period boundary.
    ///
    /// `label` selects one quota window. A provider that reports several
    /// windows records a sample per window at the same instant, and plotting
    /// them together interleaves two unrelated series into one line: it draws
    /// as a comb of vertical strokes, and the reset rule fires on every pair.
    /// Passing nil keeps every sample, which is only correct for a provider
    /// with a single window.
    init(samples: [ActivitySample], label: String? = nil) {
        let selected = label.map { wanted in
            samples.filter { $0.label == wanted }
        } ?? samples
        let ordered = selected.sorted { $0.timestamp < $1.timestamp }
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

    private init(segments: [Segment]) {
        self.segments = segments
    }

    /// Which quota window a provider's history chart plots: the first window
    /// the provider reports, which is its shortest — the same one the header
    /// pill and the Activity breakdown lead with.
    ///
    /// Falls back to the newest sample's own window when there is no live
    /// snapshot, so a chart drawn from stored history still plots one window
    /// rather than all of them.
    static func plottedLabel(windows: [UsageWindow],
                             samples: [ActivitySample]) -> String? {
        if let first = windows.first?.label { return first }
        return samples.max { $0.timestamp < $1.timestamp }?.label
    }

    var pointCount: Int { segments.reduce(0) { $0 + $1.points.count } }
    var isEmpty: Bool { segments.isEmpty }

    /// Highest reading in the window, for the chart's headline.
    var peak: Double? { segments.flatMap(\.points).map(\.percent).max() }

    /// "peak 95%", or nil when there is no history — never "peak 0%", which
    /// would read as a measured quiet day rather than an absence of data.
    var peakText: String? {
        peak.map { "peak \(Int(Statistics.roundHalfToEven($0)))%" }
    }

    /// The slice of history one chart tab draws.
    ///
    /// Segment ids are preserved rather than renumbered, so a run keeps its
    /// identity — and its colour — when the user switches tabs.
    func within(_ range: HistoryRange, now: Date) -> HistorySeries {
        switch range {
        case .day:
            let cutoff = now.addingTimeInterval(-86_400)
            let trimmed = segments.compactMap { segment -> Segment? in
                let points = segment.points.filter { $0.date >= cutoff }
                return points.isEmpty ? nil : Segment(id: segment.id,
                                                      points: points)
            }
            return HistorySeries(segments: trimmed)
        case .periods:
            // The period that just ended, and the one running now. Anything
            // older is not a comparison the user asked for.
            return HistorySeries(segments: Array(segments.suffix(2)))
        }
    }

    /// True for the run still in progress, which the chart draws in accent.
    func isCurrent(_ segment: Segment) -> Bool {
        segment.id == segments.last?.id
    }
}

/// The two views the history chart offers.
enum HistoryRange: String, CaseIterable, Identifiable, Sendable {
    case day
    case periods

    var id: String { rawValue }

    var label: String {
        switch self {
        case .day: "24 hours"
        case .periods: "Periods"
        }
    }
}
