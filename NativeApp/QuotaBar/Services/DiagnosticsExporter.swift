import Foundation

/// Builds a support report the user can read before sending.
///
/// The rule is inverted from the usual: nothing is included unless it is known
/// to be safe. No prompts, no file contents, no paths, no credentials — only
/// versions, per-provider status, and how long ago each last worked.
struct DiagnosticsExporter: Sendable {

    struct ProviderDiagnostic: Codable, Equatable, Sendable {
        let provider: String
        let status: String
        /// Labels only — never the percentages, which are the user's business.
        let windowLabels: [String]
        let adapterAvailable: Bool
        let sourceAvailable: Bool
        let lastSuccessAgeSeconds: Int?
        /// The provider's own message, redacted.
        let detail: String
    }

    struct SettingsDiagnostic: Codable, Equatable, Sendable {
        let refreshIntervalSeconds: Int
        let alertsEnabled: Bool
        let alertThresholdPercent: Int
        let geminiDailyCap: Int
        let launchAtLogin: Bool
        let automaticUpdates: Bool
        /// A count, so we never export what the user pays or which plan.
        let configuredPlanCount: Int
        /// Continuity consent only — never session counts, targets, or text.
        let continuityEnabled: Bool
        let continuityAlertsEnabled: Bool
        /// Activity Breakdown consent and scan health only. Deliberately no
        /// category, coverage, percentage, segment count, or source path.
        let activityBreakdownEnabled: Bool
        /// Nil while the feature is off, so an absent value is not read as a
        /// failure.
        let activityLastScanSucceeded: Bool?
    }

    /// Spike Guard health, and deliberately nothing else. No provider, label,
    /// rate, multiplier, timestamp, action, event ID, category, or session and
    /// project count: a support report is the last place a spike's details
    /// belong, and the shape of this struct is what guarantees they are absent.
    struct SpikeGuardDiagnostics: Codable, Equatable, Sendable {
        let enabled: Bool
        /// Nil while the feature is off, so an absent value is not read as a
        /// failure.
        let lastRefreshSucceeded: Bool?
        /// How many windows sit in each phase, keyed by the phase name only.
        let stateCounts: [String: Int]
        let activeEventCount: Int
    }

    struct Report: Codable, Equatable, Sendable {
        let appVersion: String
        let buildNumber: String
        let systemVersion: String
        let architecture: String
        let generatedAt: Date
        let historySampleCount: Int
        let supportedProviders: [String]
        let enabledProviders: [String]
        let primaryProvider: String?
        let discoveryStates: [String: String]
        let providers: [ProviderDiagnostic]
        let settings: SettingsDiagnostic
        let spikeGuard: SpikeGuardDiagnostics
    }

    /// Anything that looks like a secret, an address or a path is removed
    /// outright — including the surrounding key, so even the shape of the
    /// credential does not leak.
    private static let patterns: [String] = [
        #"(?i)\b(?:access|refresh|id|api|auth)[_-]?tokens?\b\s*[:=]?\s*"?[^\s",}\]]*"#,
        #"(?i)\bauthorization\b\s*[:=]?\s*[^\s",}\]]*"#,
        #"(?i)\bbearer\b\s+[^\s",}\]]*"#,
        #"(?i)\bsk-[A-Za-z0-9._-]+"#,
        #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#,
        #"/Users/[^\s",}\]]+"#,
    ]

    static let placeholder = "<redacted>"

    /// Redacts a string for export. The home directory is replaced with `~`
    /// first so a legitimate path stays legible without naming the user.
    static func redact(_ text: String,
                       homeDirectory: String = FileManager.default
                           .homeDirectoryForCurrentUser.path) -> String {
        var result = text
        if !homeDirectory.isEmpty {
            result = result.replacingOccurrences(of: homeDirectory, with: "~")
        }
        for pattern in patterns {
            guard let expression = try? NSRegularExpression(pattern: pattern) else {
                continue
            }
            result = expression.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result),
                withTemplate: placeholder)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func makeReport(snapshots: [UsageSnapshot],
                    settings: SettingsStore,
                    historySampleCount: Int,
                    now: Date,
                    bundle: Bundle = .main,
                    systemVersion: String = ProcessInfo.processInfo
                        .operatingSystemVersionString,
                    discoveryStates: [ProviderID: ProviderDiscoveryState] = [:],
                    activityLastScanSucceeded: Bool? = nil,
                    spikeGuardPhases: [SpikeGuardPhase] = [],
                    spikeGuardRefreshSucceeded: Bool? = nil)
        -> Report {
        Report(
            appVersion: bundle.infoDictionary?["CFBundleShortVersionString"]
                as? String ?? "unknown",
            buildNumber: bundle.infoDictionary?["CFBundleVersion"]
                as? String ?? "unknown",
            systemVersion: Self.redact(systemVersion),
            architecture: Self.architecture,
            generatedAt: now,
            historySampleCount: historySampleCount,
            supportedProviders: ProviderCatalog.entries.map { $0.id.rawValue },
            enabledProviders: ProviderCatalog.ordered(settings.enabledProviderIDs)
                .map(\.rawValue),
            primaryProvider: settings.primaryProviderID?.rawValue,
            discoveryStates: Dictionary(uniqueKeysWithValues:
                discoveryStates.map { ($0.key.rawValue, $0.value.statusLabel) }),
            providers: ProviderCatalog.entries.map { entry in
                let provider = entry.id
                let snapshot = snapshots.first { $0.provider == provider }
                return ProviderDiagnostic(
                    provider: provider.rawValue,
                    status: entry.supportStatus == .usageUnsupported
                        ? "unsupported" : snapshot?.status.rawValue ?? "absent",
                    windowLabels: snapshot?.windows.map(\.label) ?? [],
                    adapterAvailable: entry.supportStatus == .usageSupported,
                    sourceAvailable: snapshot?.hasUsableUsage ?? false,
                    lastSuccessAgeSeconds: snapshot.flatMap { snapshot in
                        snapshot.hasUsableUsage
                            ? Int(max(0, now.timeIntervalSince(snapshot.fetchedAt)))
                            : nil
                    },
                    detail: Self.redact(snapshot?.detail ?? ""))
            },
            settings: SettingsDiagnostic(
                refreshIntervalSeconds: Int(settings.refreshInterval),
                alertsEnabled: settings.alertsEnabled,
                alertThresholdPercent: Int(settings.alertThreshold),
                geminiDailyCap: settings.geminiDailyCap,
                launchAtLogin: settings.launchAtLogin,
                automaticUpdates: settings.automaticUpdates,
                configuredPlanCount: settings.plans.count,
                continuityEnabled: settings.continuityEnabled,
                continuityAlertsEnabled: settings.continuityAlertsEnabled,
                activityBreakdownEnabled: settings.activityBreakdownEnabled,
                activityLastScanSucceeded: settings.activityBreakdownEnabled
                    ? activityLastScanSucceeded : nil),
            spikeGuard: SpikeGuardDiagnostics(
                enabled: settings.spikeGuardEnabled,
                lastRefreshSucceeded: settings.spikeGuardEnabled
                    ? spikeGuardRefreshSucceeded : nil,
                stateCounts: settings.spikeGuardEnabled
                    ? Dictionary(spikeGuardPhases.map { ($0.rawValue, 1) },
                                 uniquingKeysWith: +)
                    : [:],
                activeEventCount: settings.spikeGuardEnabled
                    ? spikeGuardPhases.filter { $0 == .active || $0 == .cooldown }
                        .count
                    : 0))
    }

    /// Pretty-printed so the user can read it before deciding to send it.
    func json(for report: Report) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(report)
    }

    static var architecture: String {
        #if arch(arm64)
        "arm64"
        #elseif arch(x86_64)
        "x86_64"
        #else
        "unknown"
        #endif
    }
}
