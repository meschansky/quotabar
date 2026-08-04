import Foundation

struct ProviderManagerPresentation: Equatable, Sendable {
    struct Row: Equatable, Identifiable, Sendable {
        let entry: ProviderCatalogEntry
        let discoveryState: ProviderDiscoveryState
        let isEnabled: Bool
        let isPrimary: Bool

        var id: ProviderID { entry.id }
        var canEnable: Bool { entry.supportStatus == .usageSupported }
        var actionTitle: String { isEnabled ? "Remove" : "Add" }

        var statusText: String {
            if isEnabled { return isPrimary ? "Primary · Tracking" : "Tracking" }
            if !canEnable { return "Usage support coming soon" }
            return switch discoveryState {
            case .detecting: "Checking this Mac…"
            case .installedAndReady: "Ready to add"
            case .installedNeedsSetup: "Setup needed"
            case .notInstalled: "Not found on this Mac"
            case .unavailable: "Could not check"
            case .usageIntegrationUnsupported: "Usage support coming soon"
            }
        }

        var detailText: String {
            guard canEnable else {
                return "No stable usage source is available yet. QuotaBar will not estimate or invent quota data."
            }
            return switch discoveryState {
            case .installedNeedsSetup(let message), .unavailable(let message):
                message
            case .installedAndReady:
                entry.shortDescription + ". Installed and ready on this Mac."
            case .detecting:
                entry.shortDescription + ". Looking only for its CLI and local configuration."
            case .notInstalled:
                entry.shortDescription + ". You can add it now and finish setup later."
            case .usageIntegrationUnsupported:
                entry.setupInstructions
            }
        }
    }

    let foundRows: [Row]
    let otherRows: [Row]
    let query: String

    init(discoveryStates: [ProviderID: ProviderDiscoveryState],
         enabledProviders: Set<ProviderID>,
         primaryProvider: ProviderID?,
         query: String = "") {
        self.query = query
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let rows = ProviderCatalog.entries.compactMap { entry -> Row? in
            let state = discoveryStates[entry.id] ?? .detecting
            if !normalizedQuery.isEmpty {
                let searchable = [entry.displayName, entry.shortDescription,
                                  entry.id.rawValue].joined(separator: " ").lowercased()
                guard searchable.contains(normalizedQuery) else { return nil }
            }
            return Row(entry: entry, discoveryState: state,
                       isEnabled: enabledProviders.contains(entry.id),
                       isPrimary: primaryProvider == entry.id)
        }
        foundRows = rows.filter { $0.discoveryState.isDetected }
        otherRows = rows.filter { !$0.discoveryState.isDetected }
    }

    func row(for provider: ProviderID) -> Row? {
        (foundRows + otherRows).first { $0.id == provider }
    }
}
