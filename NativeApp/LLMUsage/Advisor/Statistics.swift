import Foundation

/// Small numeric helpers, kept identical to the Python reference so the two
/// implementations cannot drift on rounding or interpolation.
enum Statistics {

    /// Linear-interpolated percentile of an unsorted list; nil when empty.
    ///
    /// This is the same interpolation `llm_advisor.percentile` performs, not
    /// any of the several other conventions that go by the same name.
    static func percentile(_ values: [Double], p: Double) -> Double? {
        let sorted = values.sorted()
        guard let first = sorted.first else { return nil }
        guard sorted.count > 1 else { return first }
        let k = Double(sorted.count - 1) * (p / 100)
        let low = Int(k)                                  // truncates, as Python's int()
        let high = min(low + 1, sorted.count - 1)
        return sorted[low] + (sorted[high] - sorted[low]) * (k - Double(low))
    }

    /// Mean of the two middle values for an even count, matching `statistics.median`.
    static func median(_ values: [Double]) -> Double? {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return nil }
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2)
            ? (sorted[middle - 1] + sorted[middle]) / 2
            : sorted[middle]
    }

    /// Python's `round()` breaks ties to even; Swift's `rounded()` rounds away
    /// from zero. Anything shown to the user goes through this one.
    static func roundHalfToEven(_ value: Double) -> Double {
        value.rounded(.toNearestOrEven)
    }
}
