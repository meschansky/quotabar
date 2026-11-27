import Foundation

enum ProviderDiscoveryState: Equatable, Sendable {
    case detecting
    case installedAndReady
    case installedNeedsSetup(String)
    case notInstalled
    case unavailable(String)
    case usageIntegrationUnsupported

    var statusLabel: String {
        switch self {
        case .detecting: "Checking"
        case .installedAndReady: "Ready"
        case .installedNeedsSetup: "Needs login"
        case .notInstalled: "Not installed"
        case .unavailable: "Unavailable"
        case .usageIntegrationUnsupported: "Unsupported"
        }
    }

    var isDetected: Bool {
        switch self {
        case .installedAndReady, .installedNeedsSetup,
             .usageIntegrationUnsupported:
            true
        case .detecting, .notInstalled, .unavailable:
            false
        }
    }
}

struct ProviderDiscoveryEvidence: Equatable, Sendable {
    let executableFound: Bool
    let configurationFound: Bool
}

actor ProviderDiscoveryService {
    typealias Probe = @Sendable (ProviderCatalogEntry) async throws
        -> ProviderDiscoveryEvidence

    private let probe: Probe
    private var cachedStates: [ProviderID: ProviderDiscoveryState]?

    init(probe: @escaping Probe) {
        self.probe = probe
    }

    static func live(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        path: String = ProcessInfo.processInfo.environment["PATH"] ?? ""
    ) -> ProviderDiscoveryService {
        let searchDirectories = path.split(separator: ":").map(String.init)
        return ProviderDiscoveryService { entry in
            if entry.id == .opendesign {
                return ProviderDiscoveryEvidence(
                    executableFound: VelaCLI.executable(home: homeDirectory, path: path) != nil,
                    configurationFound: VelaCLI.hasLocalSession(home: homeDirectory))
            }
            let fileManager = FileManager.default
            let executableFound = entry.executableNames.contains { executable in
                searchDirectories.contains { directory in
                    fileManager.isExecutableFile(
                        atPath: URL(fileURLWithPath: directory)
                            .appendingPathComponent(executable).path)
                }
            }
            let configurationFound = entry.detectionHints.contains { hint in
                let relative = hint.hasPrefix("~/") ? String(hint.dropFirst(2)) : hint
                let url = hint.hasPrefix("~/")
                    ? homeDirectory.appendingPathComponent(relative)
                    : URL(fileURLWithPath: hint)
                var isDirectory: ObjCBool = false
                return fileManager.fileExists(atPath: url.path,
                                              isDirectory: &isDirectory)
                    && isDirectory.boolValue
            }
            return ProviderDiscoveryEvidence(
                executableFound: executableFound,
                configurationFound: configurationFound)
        }
    }

    func discover(force: Bool = false) async
        -> [ProviderID: ProviderDiscoveryState] {
        if !force, let cachedStates { return cachedStates }

        let probe = self.probe
        let states = await withTaskGroup(
            of: (ProviderID, ProviderDiscoveryState).self
        ) { group in
            for entry in ProviderCatalog.entries {
                group.addTask {
                    do {
                        let evidence = try await probe(entry)
                        return (entry.id, Self.classify(entry: entry,
                                                        evidence: evidence))
                    } catch {
                        return (entry.id, .unavailable("Local check failed"))
                    }
                }
            }
            var discovered: [ProviderID: ProviderDiscoveryState] = [:]
            for await (provider, state) in group {
                discovered[provider] = state
            }
            return discovered
        }
        cachedStates = states
        return states
    }

    nonisolated static func readyProviders(
        in states: [ProviderID: ProviderDiscoveryState]
    ) -> Set<ProviderID> {
        Set(states.compactMap { provider, state in
            state == .installedAndReady ? provider : nil
        })
    }

    nonisolated private static func classify(
        entry: ProviderCatalogEntry,
        evidence: ProviderDiscoveryEvidence
    ) -> ProviderDiscoveryState {
        guard evidence.executableFound || evidence.configurationFound else {
            return .notInstalled
        }
        guard entry.supportStatus == .usageSupported else {
            return .usageIntegrationUnsupported
        }
        guard evidence.executableFound && evidence.configurationFound else {
            return .installedNeedsSetup(entry.setupInstructions)
        }
        return .installedAndReady
    }
}
