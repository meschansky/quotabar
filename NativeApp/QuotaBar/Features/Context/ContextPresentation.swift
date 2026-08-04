import Foundation

/// Everything the context pages show, derived once and rendered verbatim.
///
/// Pure and `Equatable`, exactly like `MenuBarPresentation`, so every
/// sentence is testable without a running app. Three rules carry this
/// feature's credibility: measured figures carry no tilde while estimated
/// ones do; an MCP server's cost is genuinely unmeasurable, never "0 tok";
/// and without evidence nothing may be called unused.
struct ContextPresentation: Equatable {

    struct Row: Equatable, Identifiable {
        let item: ContextItem
        /// "~834 tok", or "not measurable" when the cost genuinely is not.
        let costText: String
        /// "3d ago", or nil when evidence is off or this item has never
        /// been seen.
        let lastUsedText: String?

        var id: String { item.id }
        var name: String { item.name }
    }

    /// One row placed in a tab, with its bar scaled against the largest item
    /// in that same tab — so a small tab is not drawn as though everything in
    /// it were tiny.
    struct TabRow: Equatable, Identifiable, Sendable {
        let row: Row
        /// 0…1. Always zero when the cost genuinely cannot be measured, which
        /// is not the same as costing nothing.
        let barFraction: Double

        var id: String { row.id }
    }

    static let unusedAfter: TimeInterval = 30 * 86_400

    let headline: String
    let subhead: String
    let rows: [Row]
    let unusedServers: [ContextItem]
    /// Nil until evidence gives something worth saying.
    let advisorLine: String?
    /// True once a CLI has reported a real figure, which is what decides
    /// whether the totals carry a tilde.
    let isMeasured: Bool
    let alwaysTokens: Int
    let onInvokeTokens: Int
    /// True while the first scan is still running. An empty ledger and an
    /// unscanned one look identical otherwise, and "~0 tok" over an empty list
    /// is a claim the app has not earned yet.
    let isScanning: Bool

    init(ledger: ContextLedger, evidence: SessionEvidence.Summary?, now: Date,
         isScanning: Bool = false) {
        self.isScanning = isScanning
        isMeasured = ledger.measured != nil
        alwaysTokens = ledger.measured?.tokens ?? ledger.alwaysTokens
        onInvokeTokens = ledger.onInvokeTokens
        if let measured = ledger.measured {
            headline = "\(Self.compact(measured.tokens)) tokens last session"
            subhead = "Measured by \(measured.cli.displayName), not estimated"
        } else {
            headline = "~\(Self.compact(ledger.alwaysTokens)) tokens before you type"
            subhead = "Estimated from file sizes · ~\(Self.compact(ledger.onInvokeTokens)) more only if invoked"
        }

        rows = ledger.items.map { item in
            Row(item: item,
                costText: item.costUnmeasurable
                    ? "not measurable"
                    : "~\(Self.compact(item.alwaysTokens)) tok",
                lastUsedText: evidence.flatMap { summary in
                    summary.lastUsed[Self.key(for: item)].map {
                        Self.age(from: $0, to: now)
                    }
                })
        }

        // Absence of a usage record is not evidence of disuse, so with the
        // scanner off nothing is ever accused of being unused.
        if let evidence {
            // A server the user has already disabled isn't "unused" advice
            // worth giving — it's already been acted on.
            unusedServers = ledger.items(kind: .mcpServer).filter(\.enabled).filter { item in
                let last = evidence.lastUsed[Self.key(for: item)]
                guard let last else { return true }
                return now.timeIntervalSince(last) > Self.unusedAfter
            }
        } else {
            unusedServers = []
        }

        advisorLine = unusedServers.isEmpty
            ? nil
            : "\(unusedServers.count) MCP server\(unusedServers.count == 1 ? "" : "s") unused in 30 days"
    }

    /// The rows one tab shows, largest first, each with its bar fraction.
    ///
    /// "Largest" is the page's overview: the biggest always-loaded items of any
    /// kind. Items whose cost cannot be measured are excluded from it entirely
    /// rather than ranked at zero.
    ///
    /// `cli` narrows to one assistant. Four CLIs' worth of skills in a single
    /// list is not a list anyone can read — the mark on each row says which is
    /// which, but it cannot answer "what does Claude alone cost me?".
    func tabRows(for tab: ContextTab, cli: ProviderID? = nil) -> [TabRow] {
        let matching = cli.map { wanted in rows.filter { $0.item.cli == wanted } }
            ?? rows

        let selected: [Row]
        if let kind = tab.kind {
            selected = matching.filter { $0.item.kind == kind }
                .sorted { lhs, rhs in
                    lhs.item.alwaysTokens == rhs.item.alwaysTokens
                        ? lhs.name < rhs.name
                        : lhs.item.alwaysTokens > rhs.item.alwaysTokens
                }
        } else {
            selected = matching.filter { !$0.item.costUnmeasurable }
                .sorted { $0.item.alwaysTokens > $1.item.alwaysTokens }
                .prefix(5)
                .map { $0 }
        }

        let largest = selected.filter { !$0.item.costUnmeasurable }
            .map(\.item.alwaysTokens).max() ?? 0
        return selected.map { row in
            let fraction = row.item.costUnmeasurable || largest <= 0
                ? 0
                : Double(row.item.alwaysTokens) / Double(largest)
            return TabRow(row: row, barFraction: fraction)
        }
    }

    /// Which assistants actually have something in this tab, in display order.
    ///
    /// Only these are offered as filters, so no chip can lead to an empty list.
    func availableCLIs(for tab: ContextTab) -> [ProviderID] {
        // Deliberately not derived from `tabRows`: that caps "Largest" at five,
        // which would hide a CLI whose items exist but fall outside the global
        // top five — and filtering to it would then show rows after all.
        let candidates = tab.kind.map { kind in
            rows.filter { $0.item.kind == kind }
        } ?? rows.filter { !$0.item.costUnmeasurable }
        let present = Set(candidates.map(\.item.cli))
        return ProviderCatalog.ordered(present)
    }

    /// "Before you type", or "Last session" once a CLI has reported a real
    /// figure — the label has to change with the number it sits above.
    var firstCardLabel: String { isMeasured ? "Last session" : "Before you type" }

    /// "~70.7k tok" when estimated, "12.3k tok" when the CLI measured it, and
    /// "—" until the scan has actually looked — never a counted-looking zero.
    var alwaysTokensText: String {
        guard !isScanning else { return "—" }
        return (isMeasured ? "" : "~") + Self.compact(alwaysTokens) + " tok"
    }

    var onInvokeTokensText: String {
        isScanning ? "—" : "~" + Self.compact(onInvokeTokens) + " tok"
    }

    /// The caption beside the page title.
    var captionText: String {
        isScanning
            ? "Reading your CLI configuration…"
            : "Estimated from file sizes · measured when the CLI reports it"
    }

    /// What an empty list says: still reading, versus genuinely nothing there.
    func emptyText(cli: ProviderID?) -> String {
        if isScanning { return "Reading your CLI configuration…" }
        guard let cli else { return "Nothing of this kind is configured." }
        return "\(cli.displayName) has nothing of this kind."
    }

    /// Nil with the scanner off: absence of a usage record is not evidence of
    /// disuse, so the card that would accuse a server does not render at all.
    var unusedServersCountText: String? {
        unusedServers.isEmpty ? nil : "\(unusedServers.count)"
    }

    private static func key(for item: ContextItem) -> String {
        item.kind == .mcpServer ? "mcp:\(item.name)" : item.name
    }

    /// "70.7k", "3.3k", "834". Truncates rather than rounds — 70,752 reads as
    /// "70.7k", not a rounded-up "70.8k" that overstates the real count.
    static func compact(_ tokens: Int) -> String {
        guard tokens >= 1_000 else { return "\(tokens)" }
        let tenths = tokens / 100
        return String(format: "%.1fk", Double(tenths) / 10)
    }

    static func age(from date: Date, to now: Date) -> String {
        let days = Int(now.timeIntervalSince(date) / 86_400)
        if days >= 1 { return "\(days)d ago" }
        let hours = Int(now.timeIntervalSince(date) / 3_600)
        return hours >= 1 ? "\(hours)h ago" : "just now"
    }
}

/// The Context page's tabs. "Largest" is the overview; the rest narrow to one
/// kind. Named for what a person would call them, not for the enum case.
enum ContextTab: String, CaseIterable, Identifiable, Sendable {
    case largest
    case skills
    case plugins
    case mcpServers
    case instructions

    var id: String { rawValue }

    var label: String {
        switch self {
        case .largest: "Largest"
        case .skills: "Skills"
        case .plugins: "Plugins"
        case .mcpServers: "MCP servers"
        case .instructions: "Instructions"
        }
    }

    /// Nil for the overview tab, which spans every kind.
    var kind: ContextKind? {
        switch self {
        case .largest: nil
        case .skills: .skill
        case .plugins: .pluginSkill
        case .mcpServers: .mcpServer
        case .instructions: .instructions
        }
    }
}
