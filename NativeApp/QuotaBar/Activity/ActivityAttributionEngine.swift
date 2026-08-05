import Foundation

struct ActivityAttributionEngine: Sendable {
    func allocate(samples: [ActivitySample],
                  segments: [ActivitySegmentEvidence]) -> [ActivityAttributionSlice] {
        let grouped = Dictionary(grouping: samples) {
            ActivityWindowKey(provider: $0.provider, label: $0.label, resetsAt: $0.resetsAt)
        }
        return grouped.flatMap { (key, values) -> [ActivityAttributionSlice] in
            let ordered = values.sorted { $0.timestamp < $1.timestamp }
            guard let first = ordered.first else { return [] }
            var output: [ActivityAttributionSlice] = []
            if first.usedPercent > 0 {
                output.append(slice(first.usedPercent, .unclassified, .unclassified,
                                    first.timestamp, first.timestamp, key))
            }
            for (previous, current) in zip(ordered, ordered.dropFirst()) {
                let delta = max(0, current.usedPercent - previous.usedPercent)
                guard delta > 0.000_001 else { continue }
                let matching = segments.filter {
                    $0.provider == key.provider
                        && $0.startedAt < current.timestamp
                        && $0.endedAt > previous.timestamp
                }
                output += allocate(delta: delta, matching: matching,
                                   from: previous.timestamp, to: current.timestamp, window: key)
            }
            return output
        }
        .sorted {
            ($0.intervalStart, $0.window.label, $0.intervalEnd, $0.category.rawValue)
                < ($1.intervalStart, $1.window.label, $1.intervalEnd, $1.category.rawValue)
        }
    }

    func reconcile(snapshot: UsageSnapshot, label: String,
                   slices: [ActivityAttributionSlice],
                   liveSegmentCount: Int? = nil) -> ActivityBreakdown? {
        guard let window = snapshot.window(labelled: label) else { return nil }
        let key = ActivityWindowKey(provider: snapshot.provider, label: label,
                                    resetsAt: window.resetsAt)
        let usedPercent = Self.sanitizedPercent(window.usedPercent)
        var totals = Dictionary(uniqueKeysWithValues:
            ActivityCategory.displayOrder.map { ($0, 0.0) })
        let matching = slices.filter {
            $0.window == key && $0.quotaDelta.isFinite && $0.quotaDelta >= 0
        }
        for item in matching {
            totals[item.category, default: 0] = Self.saturatingAdd(
                totals[item.category, default: 0], item.quotaDelta)
        }

        let raw = totals.values.reduce(0, Self.saturatingAdd)
        var reconciledDown = false
        if raw < usedPercent {
            totals[.unclassified, default: 0] += usedPercent - raw
        } else if raw > usedPercent, raw > 0 {
            reconciledDown = true
            for category in ActivityCategory.displayOrder {
                totals[category, default: 0] *= usedPercent / raw
            }
        }

        let rounded = Self.largestRemainder(totals, total: usedPercent)
        let classified = ActivityCategory.displayOrder
            .filter { $0 != .unclassified }
            .reduce(0) { $0 + (rounded[$1] ?? 0) }
        let rows = ActivityCategory.displayOrder.map { category in
            let percent = rounded[category] ?? 0
            return ActivityBreakdownRow(
                category: category, percent: percent,
                shareOfUsage: usedPercent > 0 ? percent / usedPercent : 0,
                confidence: ActivityConfidence.lowest(
                    matching.filter { $0.category == category }.map(\.confidence)))
        }
        return ActivityBreakdown(
            window: key, totalPercent: Double(Self.tickCount(for: usedPercent)) / 10,
            approximateTotal: window.approximate, rows: rows,
            classifiedCoverage: usedPercent > 0 ? classified / usedPercent : nil,
            liveSegmentCount: liveSegmentCount, reconciledDown: reconciledDown)
    }

    private func allocate(delta: Double, matching: [ActivitySegmentEvidence],
                          from start: Date, to end: Date,
                          window: ActivityWindowKey) -> [ActivityAttributionSlice] {
        guard !matching.isEmpty else {
            return [slice(delta, .unclassified, .unclassified, start, end, window)]
        }
        if matching.count == 1, let only = matching.first {
            return [slice(delta, only.category, only.confidence, start, end, window)]
        }
        let weighted = matching.compactMap { item -> (ActivitySegmentEvidence, Double)? in
            guard let weight = item.usageWeight, weight.isFinite, weight > 0 else { return nil }
            return (item, weight)
        }
        guard weighted.count == matching.count else {
            return [slice(delta, .unclassified, .unclassified, start, end, window)]
        }
        let totalWeight = weighted.reduce(0) { $0 + $1.1 }
        guard totalWeight.isFinite, totalWeight > 0 else {
            return [slice(delta, .unclassified, .unclassified, start, end, window)]
        }
        let byCategory = Dictionary(grouping: weighted, by: { $0.0.category })
        return byCategory.map { category, entries in
            let weight = entries.reduce(0) { $0 + $1.1 }
            return slice(delta * weight / totalWeight, category,
                         ActivityConfidence.lowest(entries.map { $0.0.confidence }),
                         start, end, window)
        }
    }

    private func slice(_ delta: Double, _ category: ActivityCategory,
                       _ confidence: ActivityConfidence, _ start: Date, _ end: Date,
                       _ window: ActivityWindowKey) -> ActivityAttributionSlice {
        ActivityAttributionSlice(intervalStart: start, intervalEnd: end, window: window,
                                 category: category,
                                 quotaDelta: delta.isFinite ? max(0, delta) : 0,
                                 confidence: confidence)
    }

    private static func largestRemainder(
        _ raw: [ActivityCategory: Double], total: Double
    ) -> [ActivityCategory: Double] {
        let targetTicks = tickCount(for: total)
        var ticks: [ActivityCategory: Int] = [:]
        var fractions: [(ActivityCategory, Double, Int)] = []
        for (index, category) in ActivityCategory.displayOrder.enumerated() {
            let exact = min(Double(maximumDisplayTicks),
                            sanitizedPercent(raw[category] ?? 0) * 10)
            let base = exact >= Double(maximumDisplayTicks)
                ? maximumDisplayTicks
                : Int(exact.rounded(.down))
            ticks[category] = base
            fractions.append((category, exact - Double(base), index))
        }
        var remaining = targetTicks - ticks.values.reduce(0, +)
        for item in fractions.sorted(by: {
            $0.1 == $1.1 ? $0.2 < $1.2 : $0.1 > $1.1
        }) where remaining > 0 {
            ticks[item.0, default: 0] += 1
            remaining -= 1
        }
        while remaining < 0 {
            guard let category = ActivityCategory.displayOrder.reversed().first(where: {
                ticks[$0, default: 0] > 0
            }) else { break }
            ticks[category, default: 0] -= 1
            remaining += 1
        }
        return Dictionary(uniqueKeysWithValues: ActivityCategory.displayOrder.map {
            ($0, Double(ticks[$0, default: 0]) / 10)
        })
    }

    private static let maximumDisplayTicks = Int.max / ActivityCategory.displayOrder.count
    private static let maximumDisplayPercent = Double(maximumDisplayTicks) / 10

    private static func sanitizedPercent(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return 0 }
        return min(value, maximumDisplayPercent)
    }

    private static func saturatingAdd(_ lhs: Double, _ rhs: Double) -> Double {
        let left = sanitizedPercent(lhs)
        let right = sanitizedPercent(rhs)
        guard left < maximumDisplayPercent else { return maximumDisplayPercent }
        return right >= maximumDisplayPercent - left
            ? maximumDisplayPercent
            : left + right
    }

    private static func tickCount(for total: Double) -> Int {
        let exact = sanitizedPercent(total) * 10
        guard exact < Double(maximumDisplayTicks) else { return maximumDisplayTicks }
        return max(0, Int(exact.rounded()))
    }
}
