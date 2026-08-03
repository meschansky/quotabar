import Foundation

/// What kind of thing is occupying context.
enum ContextKind: String, Codable, Sendable, CaseIterable {
    case instructions, skill, pluginSkill, mcpServer, agent, command, hook
    /// Found but unparseable. Present so a broken config reads as "could not
    /// read this" rather than silently shrinking the total.
    case unreadable
}

/// When a cost is paid. The distinction is the point of the whole feature.
enum LoadTiming: Sendable { case always, onInvoke }

/// Global configuration, or one project stacked on top of it.
enum Scope: Equatable, Hashable, Sendable {
    case global
    case project(String)
}

/// A project the user has actually worked in.
struct ProjectRef: Equatable, Hashable, Sendable {
    let name: String
    let path: URL
}

/// One thing loaded by one CLI.
struct ContextItem: Equatable, Identifiable, Sendable {
    let cli: ProviderID
    let kind: ContextKind
    let name: String
    /// The item's own description, verbatim. Never paraphrased.
    let detail: String
    let path: URL
    /// Billed on every request.
    let alwaysTokens: Int
    /// Billed only when the model reaches for it.
    let onInvokeTokens: Int
    let enabled: Bool
    let scope: Scope
    /// Nil unless session evidence is enabled.
    var lastUsed: Date?
    /// True when the cost genuinely cannot be determined — MCP servers, whose
    /// schemas exist only once the server is running.
    var costUnmeasurable: Bool = false

    var id: String { "\(cli.rawValue)|\(kind.rawValue)|\(path.path)|\(name)" }
}

/// Vendor-reported startup cost, read from a transcript's own `usage` record.
struct MeasuredStartup: Equatable, Sendable {
    let cli: ProviderID
    let tokens: Int
    let at: Date
}

/// Everything one scan found.
struct ContextLedger: Equatable, Sendable {
    let items: [ContextItem]
    let scope: Scope
    /// Nil unless evidence is enabled and a session was found.
    let measured: MeasuredStartup?

    private var counted: [ContextItem] { items.filter(\.enabled) }

    var alwaysTokens: Int { counted.reduce(0) { $0 + $1.alwaysTokens } }
    var onInvokeTokens: Int { counted.reduce(0) { $0 + $1.onInvokeTokens } }

    func items(for cli: ProviderID) -> [ContextItem] {
        items.filter { $0.cli == cli }
    }

    func items(kind: ContextKind) -> [ContextItem] {
        items.filter { $0.kind == kind }
    }

    func alwaysTokens(for cli: ProviderID) -> Int {
        counted.filter { $0.cli == cli }.reduce(0) { $0 + $1.alwaysTokens }
    }
}
