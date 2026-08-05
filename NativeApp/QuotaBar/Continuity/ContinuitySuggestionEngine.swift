import Foundation

/// Pure capacity-safe target ranking for Continuity Mode.
///
/// Suggests a handoff only when a recent session's source looks at risk of
/// running out and a different, measured, ready provider has spare capacity.
/// Ranking is about available capacity only — never model quality.
struct ContinuitySuggestionEngine: Sendable {

    init() {}

    func suggest(
        sessions: [HandoffSessionSummary],
        forecasts: [ProviderID: [UsageForecast]],
        advisor: AdvisorSummary,
        enabledProviders: Set<ProviderID>,
        connectionStates: [ProviderID: ConnectionState],
        now: Date
    ) -> ContinuitySuggestion? {
        let proactive = sessions
            .filter { isProactivelyRecent($0.modifiedAt, now: now) }
            .sorted { $0.modifiedAt > $1.modifiedAt }

        for session in proactive {
            guard enabledProviders.contains(session.provider) else { continue }
            guard connectionStates[session.provider] == .connected else { continue }
            guard let reason = sourceRisk(
                provider: session.provider,
                forecasts: forecasts,
                advisor: advisor
            ) else { continue }
            guard let target = firstEligibleTarget(
                excluding: session.provider,
                advisor: advisor,
                enabledProviders: enabledProviders,
                connectionStates: connectionStates
            ) else { continue }

            return ContinuitySuggestion(
                sessionID: session.id,
                source: session.provider,
                target: target.provider,
                targetCapacityHours: target.capacityHours,
                targetRateEstimated: target.estimated,
                reason: reason
            )
        }
        return nil
    }

    // MARK: - Rules

    /// Proactive recency is a closed interval: age in `0...900` seconds.
    private func isProactivelyRecent(_ modifiedAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(modifiedAt)
        return age >= 0 && age <= ContinuityLimits.proactiveSessionRecency
    }

    /// Prefer a non-approximate unsafe forecast; otherwise feature readiness
    /// `.notReady`. Missing evidence means no risk claim.
    private func sourceRisk(
        provider: ProviderID,
        forecasts: [ProviderID: [UsageForecast]],
        advisor: AdvisorSummary
    ) -> ContinuityReason? {
        if let windows = forecasts[provider] {
            let authoritative = windows.filter { !$0.label.hasPrefix("~") }
            if let unsafe = authoritative.first(where: { $0.state == .unsafe }) {
                return .forecastRunningOut(emptyIn: unsafe.emptyIn, leadTime: unsafe.leadTime)
            }
            // If any non-approximate forecast is present and none is unsafe,
            // fall through to readiness only when forecasts do not contradict
            // with a safe/tight reading? Plan: "classify risk when a
            // non-approximate source forecast is `.unsafe`, otherwise when
            // feature readiness is `.notReady`."
            // So unsafe forecast wins; otherwise readiness.
        }

        if advisor.readiness[provider]?[.feature] == .notReady {
            return .cannotFitTypicalFeature
        }
        return nil
    }

    private func firstEligibleTarget(
        excluding source: ProviderID,
        advisor: AdvisorSummary,
        enabledProviders: Set<ProviderID>,
        connectionStates: [ProviderID: ConnectionState]
    ) -> RankedProvider? {
        advisor.ranked.first { ranked in
            ranked.provider != source
                && Self.hasSpareCapacity(
                    ranked, advisor: advisor,
                    enabledProviders: enabledProviders,
                    connectionStates: connectionStates)
        }
    }

    /// Every provider that could take work right now. The relay uses this to
    /// offer a return handoff once the original provider recovers, on exactly
    /// the same evidence the outbound suggestion used.
    func providersWithSpareCapacity(
        advisor: AdvisorSummary,
        enabledProviders: Set<ProviderID>,
        connectionStates: [ProviderID: ConnectionState]
    ) -> Set<ProviderID> {
        Set(advisor.ranked
            .filter {
                Self.hasSpareCapacity(
                    $0, advisor: advisor, enabledProviders: enabledProviders,
                    connectionStates: connectionStates)
            }
            .map(\.provider))
    }

    private static func hasSpareCapacity(
        _ ranked: RankedProvider,
        advisor: AdvisorSummary,
        enabledProviders: Set<ProviderID>,
        connectionStates: [ProviderID: ConnectionState]
    ) -> Bool {
        let provider = ranked.provider
        guard enabledProviders.contains(provider) else { return false }
        guard connectionStates[provider] == .connected else { return false }
        // Gemini and other approximate quota sources can never be definitive.
        guard !ranked.approximate else { return false }
        // estimated == true is allowed only when quota itself is authoritative.
        // (approximate == false already enforced above.)
        return advisor.readiness[provider]?[.feature] == .ready
    }
}
