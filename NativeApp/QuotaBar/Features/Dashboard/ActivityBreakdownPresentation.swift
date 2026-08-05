import Foundation

/// Everything the Activity Breakdown card renders, derived without SwiftUI.
///
/// The view draws these values and nothing else: it never divides, rounds,
/// reconciles, or decides wording. Category values are QuotaBar's own local
/// estimate; the total belongs to the provider.
struct ActivityBreakdownPresentation: Equatable, Sendable {

    enum State: Equatable, Sendable {
        /// No consent yet: privacy explanation and the opt-in action.
        case disabled
        /// Consented, first scan in flight.
        case scanning
        /// The window exists but has no usage to divide.
        case noUsage
        /// Attribution to show, whether fully classified or still learning.
        case data
        /// A provider with no verified local evidence source.
        case unsupported
        /// The last safe aggregate, with a refresh failure stated.
        case failed
    }

    struct Row: Equatable, Identifiable, Sendable {
        let category: ActivityCategory
        let title: String
        /// The displayed quota value, already rounded to the 0.1 the row shows.
        /// Present so the sum invariant is checkable without parsing text.
        let percent: Double
        /// "4.2%" — this category's share of the provider's quota.
        let percentText: String
        /// "42% of use" — the same value as a share of the selected total.
        let shareText: String
        /// 0…1 bar width. Share of the selected total, never a second quota scale.
        let share: Double
        let tint: RGB
        let accessibilityLabel: String

        var id: ActivityCategory { category }
    }

    struct WindowOption: Equatable, Identifiable, Sendable {
        /// The provider's own window label, passed back verbatim on selection.
        let label: String
        /// "Current 5-hour window" — never "Today"; a quota window need not
        /// align with a calendar day.
        let title: String

        var id: String { label }
    }

    let provider: ProviderID
    let state: State
    let title: String
    let subtitle: String
    /// "10.0% used", or "~41.0% used" when the provider's own total is an
    /// estimate. Nil when there is no authoritative total to show.
    let totalText: String?
    let totalAccessibilityLabel: String?
    let windowOptions: [WindowOption]
    let selectedLabel: String?
    let rows: [Row]
    let coverageText: String?
    let segmentCountText: String?
    let noteText: String
    let actionTitle: String?
    let isLearning: Bool
    let isStale: Bool
    let isApproximateTotal: Bool
    /// Spoken proof of the reconciliation invariant. Deliberately an
    /// accessibility string rather than celebratory UI chrome.
    let sumCheckAccessibilityLabel: String?

    static let estimatedPhrase = "estimated from local session evidence"
    static let learningPhrase = "Learning from local sessions"
    static let noGuessPhrase = "QuotaBar will not guess from billing data alone."
    static let refreshFailurePhrase = "Activity evidence could not refresh"
    static let noUsagePhrase = "No usage in this window yet"
    static let enableActionTitle = "Enable Activity Breakdown"

    static let consentExplanation =
        "Estimate what your Claude and Codex quota was used for. QuotaBar reads "
        + "recent user messages from local session logs and classifies them on "
        + "this Mac. Conversation text is never stored or sent."

    static func disabled(provider: ProviderID) -> Self {
        Self(provider: provider, state: .disabled, title: "Activity breakdown",
             subtitle: consentExplanationSubtitle, totalText: nil,
             totalAccessibilityLabel: nil, windowOptions: [], selectedLabel: nil,
             rows: [], coverageText: nil, segmentCountText: nil,
             noteText: consentExplanation, actionTitle: enableActionTitle,
             isLearning: false, isStale: false, isApproximateTotal: false,
             sumCheckAccessibilityLabel: nil)
    }

    static func make(provider: ProviderID,
                     selectedLabel: String?,
                     enabled: Bool,
                     providerState: ActivityAttributionCoordinator.ProviderState,
                     snapshot: UsageSnapshot?,
                     breakdown: ActivityBreakdown?) -> Self {
        guard enabled, providerState != .disabled else {
            return disabled(provider: provider)
        }

        let options = (snapshot?.windows ?? []).map {
            WindowOption(label: $0.label, title: windowTitle(for: $0.label))
        }
        let label = selectedLabel ?? options.first?.label
        let window = snapshot?.windows.first { $0.label == label }
        let isStale = snapshot?.status == .stale
        let approximate = breakdown?.approximateTotal ?? window?.approximate ?? false
        let subtitle = [label.map(windowTitle(for:)), estimatedPhrase]
            .compactMap { $0 }.joined(separator: " · ")

        guard let breakdown, let label else {
            return Self(
                provider: provider,
                state: providerState == .failed ? .failed : .scanning,
                title: "Activity breakdown", subtitle: subtitle, totalText: nil,
                totalAccessibilityLabel: nil, windowOptions: options,
                selectedLabel: label, rows: [], coverageText: nil,
                segmentCountText: nil,
                noteText: providerState == .failed
                    ? "\(refreshFailurePhrase). No attribution is stored yet."
                    : "Reading local session evidence…",
                actionTitle: nil, isLearning: false, isStale: isStale,
                isApproximateTotal: approximate, sumCheckAccessibilityLabel: nil)
        }

        let total = breakdown.totalPercent
        let totalText = "\(approximate ? "~" : "")\(percentText(total))% used"
        guard total > 0 else {
            return Self(
                provider: provider, state: .noUsage, title: "Activity breakdown",
                subtitle: subtitle, totalText: nil, totalAccessibilityLabel: nil,
                windowOptions: options, selectedLabel: label, rows: [],
                coverageText: nil, segmentCountText: nil, noteText: noUsagePhrase,
                actionTitle: nil, isLearning: false, isStale: isStale,
                isApproximateTotal: approximate, sumCheckAccessibilityLabel: nil)
        }

        let rows = breakdown.rows.map { row(from: $0, total: total) }
        let classified = breakdown.rows
            .filter { $0.category != .unclassified }
            .reduce(0) { $0 + $1.percent }
        let isLearning = classified <= 0
        let state: State
        switch providerState {
        case .unsupported: state = .unsupported
        case .failed: state = .failed
        default: state = .data
        }

        return Self(
            provider: provider, state: state, title: "Activity breakdown",
            subtitle: subtitle, totalText: totalText,
            totalAccessibilityLabel: "\(percentText(total))% used"
                + (approximate ? ", approximate provider total"
                               : ", provider-reported total"),
            windowOptions: options, selectedLabel: label, rows: rows,
            coverageText: coverageText(breakdown, state: state),
            segmentCountText: segmentCountText(breakdown, state: state),
            noteText: note(state: state, provider: provider, isStale: isStale,
                           isLearning: isLearning, approximate: approximate),
            actionTitle: nil, isLearning: isLearning, isStale: isStale,
            isApproximateTotal: approximate,
            sumCheckAccessibilityLabel:
                "Estimated categories add up to \(totalText).")
    }

    // MARK: - Fixed presentation values

    static func displayName(for category: ActivityCategory) -> String {
        switch category {
        case .buildEdit: "Build & edit"
        case .debugTest: "Debug & test"
        case .planDesign: "Plan & design"
        case .reviewExplain: "Review & explain"
        case .researchExplore: "Research & explore"
        case .unclassified: "Unclassified"
        }
    }

    /// Fixed per category so colour and position stay learnable across
    /// refreshes. Colour is never the only carrier: every row states both
    /// numbers in text.
    static func tint(for category: ActivityCategory) -> RGB {
        switch category {
        case .buildEdit: Palette.accent
        case .debugTest: Palette.watch
        case .planDesign: Palette.systemBlue
        case .reviewExplain: RGB(0x9B7BE0)
        case .researchExplore: RGB(0xD86FA6)
        case .unclassified: Palette.unknown
        }
    }

    private static let consentExplanationSubtitle =
        "Off until you turn it on · \(estimatedPhrase)"

    private static func row(from value: ActivityBreakdownRow,
                            total: Double) -> Row {
        let share = total > 0 ? max(0, min(1, value.percent / total)) : 0
        let title = displayName(for: value.category)
        let percent = percentText(value.percent)
        let shareText = "\(Int((share * 100).rounded()))% of use"
        return Row(
            category: value.category, title: title, percent: max(0, value.percent),
            percentText: "\(percent)%", shareText: shareText, share: share,
            tint: tint(for: value.category),
            accessibilityLabel:
                "\(title), \(percent)% of quota, \(shareText), estimated")
    }

    private static func windowTitle(for label: String) -> String {
        switch label {
        case "5h": "Current 5-hour window"
        case "week": "Current weekly window"
        case "~day": "Current daily window"
        case "day": "Current daily window"
        default: "Current \(label) window"
        }
    }

    private static func percentText(_ value: Double) -> String {
        String(format: "%.1f", max(0, value))
    }

    private static func coverageText(_ breakdown: ActivityBreakdown,
                                     state: State) -> String? {
        guard state != .unsupported,
              let coverage = breakdown.classifiedCoverage, coverage > 0
        else { return nil }
        return "\(Int((coverage * 100).rounded()))% classified"
    }

    private static func segmentCountText(_ breakdown: ActivityBreakdown,
                                         state: State) -> String? {
        guard state != .unsupported,
              let count = breakdown.liveSegmentCount, count > 0
        else { return nil }
        return "\(count) segment\(count == 1 ? "" : "s")"
    }

    private static func note(state: State, provider: ProviderID, isStale: Bool,
                             isLearning: Bool, approximate: Bool) -> String {
        var parts: [String] = []
        switch state {
        case .unsupported:
            parts.append("Not enough local evidence to classify "
                         + "\(provider.displayName) activity.")
            parts.append(noGuessPhrase)
        case .failed:
            parts.append("\(refreshFailurePhrase). Showing the last safe estimate.")
        case .data where isLearning:
            parts.append(learningPhrase)
        default:
            parts.append("Categories are QuotaBar's local estimate; the total is "
                         + "reported by \(provider.displayName).")
        }
        if isStale {
            parts.append("Stale usage — no new attribution was added.")
        }
        if approximate, state != .unsupported {
            parts.append("The provider total itself is approximate.")
        }
        return parts.joined(separator: " ")
    }
}
