import Foundation

enum ProviderSupportStatus: String, Codable, Equatable, Sendable {
    case usageSupported
    case usageUnsupported
}

enum ProviderUsageSource: String, Codable, Equatable, Sendable {
    case networkAPI
    case authenticatedCLI
    case localSessionLog
    case localBillingLog
    case localEstimate
}

struct ProviderCatalogEntry: Equatable, Identifiable, Sendable {
    let id: ProviderID
    let displayName: String
    let activeModelName: String?
    let logoAssetName: String?
    let brandMonogram: String
    let shortDescription: String
    let executableNames: [String]
    let detectionHints: [String]
    let supportStatus: ProviderSupportStatus
    let usageSource: ProviderUsageSource?
    let supportsAuthoritativeQuota: Bool
    let setupInstructions: String
    let documentationURL: URL
    let orderingPriority: Int
}

enum ProviderCatalog {
    static let entries: [ProviderCatalogEntry] = [
        entry(.claude, description: "Anthropic's coding CLI",
              executables: ["claude"], hints: ["~/.claude"],
              source: .networkAPI, authoritative: true,
              setup: "Install Claude Code, then in Terminal run: claude — and type /login once.",
              docs: "https://docs.anthropic.com/en/docs/claude-code/overview", priority: 10),
        entry(.codex, description: "OpenAI's coding CLI",
              executables: ["codex"], hints: ["~/.codex"],
              source: .localSessionLog, authoritative: true,
              setup: "Install Codex, then in Terminal run: codex — sign in there so it writes its local usage files.",
              docs: "https://developers.openai.com/codex/cli", priority: 20),
        entry(.grok, description: "xAI coding usage",
              executables: ["grok"], hints: ["~/.grok"],
              source: .localBillingLog, authoritative: true,
              setup: "Install Grok, then in Terminal run: grok — sign in there so its local billing log exists.",
              docs: "https://docs.x.ai/", priority: 30),
        entry(.gemini, description: "Google's Gemini CLI",
              executables: ["gemini"], hints: ["~/.gemini"],
              source: .localEstimate, authoritative: false,
              setup: "Install Gemini CLI, then in Terminal run: gemini — and sign in. QuotaBar labels its usage as estimated.",
              docs: "https://github.com/google-gemini/gemini-cli", priority: 40),
        entry(.opendesign, description: "OpenDesign Coding Plan via Vela",
              executables: ["vela"], hints: ["~/.amr/config.json"],
              source: .authenticatedCLI, authoritative: true,
              setup: "Install Vela CLI and run vela login in Terminal.",
              docs: "https://github.com/nexu-io/open-design/blob/main/deploy/README.md",
              priority: 45),
        unsupported(.kimi, description: "Kimi Code CLI",
                    executables: ["kimi"], hints: ["~/.kimi-code"],
                    setup: "Install Kimi Code and sign in there. Quota monitoring is coming soon.",
                    docs: "https://www.kimi.com/code/docs/en/kimi-code-cli/", priority: 50),
        unsupported(.kiro, description: "Kiro CLI",
                    executables: ["kiro", "kiro-cli"], hints: ["~/.kiro"],
                    setup: "Install Kiro CLI and sign in there. Quota monitoring is coming soon.",
                    docs: "https://kiro.dev/docs/cli/", priority: 60),
        unsupported(.qwen, description: "Alibaba Cloud Coding Plan used by Qwen Code",
                    executables: ["qwen"], hints: ["~/.qwen"],
                    setup: "Configure Qwen Code with Alibaba Cloud Coding Plan. Other Qwen backends have separate quotas.",
                    docs: "https://qwenlm.github.io/qwen-code-docs/en/users/configuration/auth/", priority: 70),
        unsupported(.copilot, description: "GitHub Copilot and Copilot CLI",
                    executables: ["copilot", "gh"], hints: ["~/.config/gh"],
                    setup: "Install GitHub Copilot or Copilot CLI and sign in with GitHub. Usage monitoring is coming soon.",
                    docs: "https://docs.github.com/en/copilot", priority: 80),
    ]

    static let usageSupportedIDs: [ProviderID] = entries.compactMap {
        $0.supportStatus == .usageSupported ? $0.id : nil
    }

    static func entry(for provider: ProviderID) -> ProviderCatalogEntry? {
        entries.first { $0.id == provider }
    }

    static func isUsageSupported(_ provider: ProviderID) -> Bool {
        entry(for: provider)?.supportStatus == .usageSupported
    }

    static func ordered(_ providers: Set<ProviderID>) -> [ProviderID] {
        entries.compactMap { providers.contains($0.id) ? $0.id : nil }
    }

    static func priority(for provider: ProviderID) -> Int {
        entry(for: provider)?.orderingPriority ?? .max
    }

    private static func entry(
        _ id: ProviderID, description: String, executables: [String],
        hints: [String], source: ProviderUsageSource, authoritative: Bool,
        setup: String, docs: String, priority: Int
    ) -> ProviderCatalogEntry {
        ProviderCatalogEntry(
            id: id, displayName: id.displayName, activeModelName: nil,
            logoAssetName: id == .opendesign ? nil : id.rawValue, brandMonogram: monogram(for: id),
            shortDescription: description, executableNames: executables,
            detectionHints: hints, supportStatus: .usageSupported,
            usageSource: source, supportsAuthoritativeQuota: authoritative,
            setupInstructions: setup, documentationURL: URL(string: docs)!,
            orderingPriority: priority)
    }

    private static func unsupported(
        _ id: ProviderID, description: String, executables: [String],
        hints: [String], setup: String, docs: String, priority: Int
    ) -> ProviderCatalogEntry {
        ProviderCatalogEntry(
            id: id, displayName: id.displayName, activeModelName: nil,
            logoAssetName: nil, brandMonogram: monogram(for: id),
            shortDescription: description, executableNames: executables,
            detectionHints: hints, supportStatus: .usageUnsupported,
            usageSource: nil, supportsAuthoritativeQuota: false,
            setupInstructions: setup, documentationURL: URL(string: docs)!,
            orderingPriority: priority)
    }

    private static func monogram(for id: ProviderID) -> String {
        switch id {
        case .qwen: "Q"
        case .copilot: "GH"
        default: String(id.displayName.prefix(1))
        }
    }
}
