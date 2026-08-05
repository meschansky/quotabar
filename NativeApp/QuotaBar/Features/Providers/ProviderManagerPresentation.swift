import Foundation

struct ProviderManagerPresentation: Equatable, Sendable {
    struct Row: Equatable, Identifiable, Sendable {
        let entry: ProviderCatalogEntry
        let discoveryState: ProviderDiscoveryState
        let isEnabled: Bool
        let isPrimary: Bool

        var id: ProviderID { entry.id }
        var canEnable: Bool { entry.supportStatus == .usageSupported }
        var isRecommended: Bool { id == .claude && discoveryState.isDetected }
        var actionTitle: String {
            if isEnabled { return "Remove" }
            return discoveryState.isDetected ? "Add" : "Add manually"
        }

        var statusText: String {
            if isEnabled { return isPrimary ? "Primary · Tracking" : "Tracking" }
            if !canEnable { return "Coming soon" }
            return switch discoveryState {
            case .detecting: "Checking this Mac…"
            case .installedAndReady: "Ready"
            case .installedNeedsSetup: "Needs login"
            case .notInstalled: "Not installed"
            case .unavailable: "Unavailable"
            case .usageIntegrationUnsupported: "Coming soon"
            }
        }

        var detailText: String {
            guard canEnable else {
                return "No stable usage source is available yet. QuotaBar will not estimate or invent quota data."
            }
            return switch discoveryState {
            // The bare message only names the fault ("not signed in"); the row
            // is the one place a stuck user looks, so it carries the fix.
            case .installedNeedsSetup(let message), .unavailable(let message):
                RecoveryAction.instruction(for: entry.id,
                                           state: .needsLogin(message)) ?? message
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
