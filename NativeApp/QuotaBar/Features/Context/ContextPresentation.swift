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

    static let unusedAfter: TimeInterval = 30 * 86_400

    let headline: String
    let subhead: String
    let rows: [Row]
    let unusedServers: [ContextItem]
    /// Nil until evidence gives something worth saying.
    let advisorLine: String?

    init(ledger: ContextLedger, evidence: SessionEvidence.Summary?, now: Date) {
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
