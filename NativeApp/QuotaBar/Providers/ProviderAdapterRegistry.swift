import Foundation

/// The single compile-time registry for live quota adapters.
///
/// Catalog presence alone never makes a provider fetchable. A provider must
/// pass the truthfulness gate, be marked usage-supported in the catalog, and
/// have a concrete adapter here. This keeps informational providers from
/// accidentally entering refresh, alert, or recommendation pipelines.
enum ProviderAdapterRegistry {
    static func makeProviders(settings: SettingsStore) -> [any UsageProvider] {
        ProviderCatalog.usageSupportedIDs.compactMap {
            makeProvider($0, settings: settings)
        }
    }

    static func makeProvider(
        _ provider: ProviderID,
        settings: SettingsStore
    ) -> (any UsageProvider)? {
        switch provider {
        case .claude:
            ClaudeProvider()
        case .codex:
            CodexProvider()
        case .grok:
            GrokProvider()
        case .gemini:
            configuredGemini(settings: settings)
        case .opendesign:
            OpenDesignProvider()
        case .kimi, .kiro, .qwen, .copilot:
            nil
        }
    }

    private static func configuredGemini(
        settings: SettingsStore
    ) -> GeminiProvider {
        var provider = GeminiProvider()
        provider.dailyCap = settings.geminiDailyCap
        return provider
    }
}
