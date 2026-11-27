import Combine
import Foundation

enum MenuBarDisplayMode: String, Codable, CaseIterable, Sendable {
    case iconAndPercent, icon, percent
}

/// User preferences and small pieces of carried-over state.
///
/// `UserDefaults` is thread-safe, so this is safe to share. The publisher lets
/// presentation roots redraw immediately when the live alert threshold moves.
final class SettingsStore: ObservableObject, @unchecked Sendable {

    /// Refresh intervals the UI offers, in seconds.
    static let allowedRefreshIntervals: [TimeInterval] = [60, 300, 600, 900]
    static let defaultGeminiDailyCap = 1_000

    /// What the slider offers. It stops at 95 rather than 100: a warning that
    /// can only arrive once the window is already spent is not a warning.
    /// The stored getter still clamps to 1…100, which defends against values
    /// written by older builds.
    static let alertThresholdRange: ClosedRange<Double> = 50...95
    static let alertThresholdStep: Double = 5

    private let defaults: UserDefaults
    let objectWillChange = ObservableObjectPublisher()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private enum Key {
        static let geminiDailyCap = "geminiDailyCap"
        static let refreshInterval = "refreshInterval"
        static let alertThreshold = "alertThreshold"
        static let launchAtLogin = "launchAtLogin"
        static let automaticUpdates = "automaticUpdates"
        static let alertsEnabled = "alertsEnabled"
        static let menuBarDisplayMode = "menuBarDisplayMode"
        static let forecastAlertsEnabled = "forecastAlertsEnabled"
        static let disabledAlertProviders = "disabledAlertProviders"
        static let plans = "plans"
        static let periodTrackers = "periodTrackers"
        static let alertState = "alertState"
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let hasImportedPlans = "hasImportedPlans"
        static let sessionEvidenceEnabled = "sessionEvidenceEnabled"
        static let continuityEnabled = "continuityEnabled"
        static let continuityAlertsEnabled = "continuityAlertsEnabled"
        static let continuityAlertMemory = "continuityAlertMemory"
        static let continuityRelayReceipts = "continuityRelayReceipts"
        static let activityBreakdownEnabled = "activityBreakdownEnabled"
        static let spikeGuardEnabled = "spikeGuardEnabled"
        static let dailyWorkGoal = "dailyWorkGoal"
        static let enabledProviderIDs = "enabledProviderIDs"
        static let primaryProviderID = "primaryProviderID"
        static let hasInitializedProviderSelection = "hasInitializedProviderSelection"
    }

    // MARK: - Today's goal

    /// "yyyy-MM-dd" in the user's own calendar, so the day rolls over where
    /// they are rather than in UTC.
    static func localDateKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0,
                      parts.month ?? 0, parts.day ?? 0)
    }

    /// Today's goal, or nil.
    ///
    /// A goal set yesterday is ignored rather than applied — it is a number the
    /// user chose for a different day. It is deliberately not erased: reading
    /// should not destroy, and tomorrow's write will replace it anyway.
    func dailyWorkGoal(now: Date = Date(),
                       calendar: Calendar = .current) -> DailyWorkGoal? {
        guard let goal: DailyWorkGoal = decode(Key.dailyWorkGoal) else {
            return nil
        }
        return goal.localDateKey == Self.localDateKey(now, calendar: calendar)
            ? goal : nil
    }

    func setDailyWorkGoal(_ hours: Double,
                          now: Date = Date(),
                          calendar: Calendar = .current) {
        let clamped = min(max(hours, DailyGoalLimits.range.lowerBound),
                          DailyGoalLimits.range.upperBound)
        objectWillChange.send()
        encode(DailyWorkGoal(localDateKey: Self.localDateKey(now,
                                                             calendar: calendar),
                             targetHours: clamped),
               for: Key.dailyWorkGoal)
    }

    /// The user's `plans.json` is read once and then left alone; after that the
    /// prices are theirs to edit here.
    var hasImportedPlans: Bool {
        get { defaults.bool(forKey: Key.hasImportedPlans) }
        set { defaults.set(newValue, forKey: Key.hasImportedPlans) }
    }

    // MARK: - Preferences

    /// Gemini reports no quota, so the denominator is whatever the user's plan
    /// actually allows.
    var geminiDailyCap: Int {
        get {
            let stored = defaults.integer(forKey: Key.geminiDailyCap)
            return stored > 0 ? stored : Self.defaultGeminiDailyCap
        }
        set { defaults.set(max(1, newValue), forKey: Key.geminiDailyCap) }
    }

    var refreshInterval: TimeInterval {
        get {
            let stored = defaults.double(forKey: Key.refreshInterval)
            return Self.allowedRefreshIntervals.contains(stored) ? stored : 300
        }
        set {
            // Snap to the nearest offered value rather than trusting the caller.
            let nearest = Self.allowedRefreshIntervals
                .min { abs($0 - newValue) < abs($1 - newValue) } ?? 300
            defaults.set(nearest, forKey: Key.refreshInterval)
        }
    }

    var alertThreshold: Double {
        get {
            let stored = defaults.double(forKey: Key.alertThreshold)
            return stored > 0 ? stored : UsageThresholds.warningPercent
        }
        set {
            let value = min(100, max(1, newValue))
            guard value != alertThreshold else { return }
            objectWillChange.send()
            defaults.set(value, forKey: Key.alertThreshold)
        }
    }

    var launchAtLogin: Bool {
        get { defaults.bool(forKey: Key.launchAtLogin) }
        set { defaults.set(newValue, forKey: Key.launchAtLogin) }
    }

    var alertsEnabled: Bool {
        get { defaults.bool(forKey: Key.alertsEnabled) }
        set { defaults.set(newValue, forKey: Key.alertsEnabled) }
    }

    var menuBarDisplayMode: MenuBarDisplayMode {
        get {
            defaults.string(forKey: Key.menuBarDisplayMode)
                .flatMap(MenuBarDisplayMode.init(rawValue:)) ?? .iconAndPercent
        }
        set {
            guard newValue != menuBarDisplayMode else { return }
            objectWillChange.send()
            defaults.set(newValue.rawValue, forKey: Key.menuBarDisplayMode)
        }
    }

    var forecastAlertsEnabled: Bool {
        get { defaults.object(forKey: Key.forecastAlertsEnabled) as? Bool ?? true }
        set {
            guard newValue != forecastAlertsEnabled else { return }
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.forecastAlertsEnabled)
        }
    }

    private var disabledAlertProviders: Set<ProviderID> {
        get { decode(Key.disabledAlertProviders) ?? [] }
        set { encode(newValue, for: Key.disabledAlertProviders) }
    }

    func alertsEnabled(for provider: ProviderID) -> Bool {
        !disabledAlertProviders.contains(provider)
    }

    func setAlertsEnabled(_ enabled: Bool, for provider: ProviderID) {
        var disabled = disabledAlertProviders
        let changed = enabled
            ? disabled.remove(provider) != nil
            : disabled.insert(provider).inserted
        guard changed else { return }
        objectWillChange.send()
        disabledAlertProviders = disabled
    }

    var automaticUpdates: Bool {
        get { defaults.object(forKey: Key.automaticUpdates) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.automaticUpdates) }
    }

    var hasCompletedOnboarding: Bool {
        get { defaults.bool(forKey: Key.hasCompletedOnboarding) }
        set { defaults.set(newValue, forKey: Key.hasCompletedOnboarding) }
    }

    // MARK: - Provider selection

    var hasInitializedProviderSelection: Bool {
        defaults.bool(forKey: Key.hasInitializedProviderSelection)
    }

    var enabledProviderIDs: Set<ProviderID> {
        decode(Key.enabledProviderIDs) ?? []
    }

    var primaryProviderID: ProviderID? {
        guard let raw = defaults.string(forKey: Key.primaryProviderID),
              let provider = ProviderID(rawValue: raw),
              enabledProviderIDs.contains(provider) else { return nil }
        return provider
    }

    func initializeProviderSelection(readyProviders: Set<ProviderID>) {
        guard !hasInitializedProviderSelection else { return }
        let ready = readyProviders.filter(ProviderCatalog.isUsageSupported)
        let selected: ProviderID? = ready.contains(.claude)
            ? .claude : ProviderCatalog.ordered(ready).first
        replaceProviderSelection(enabled: selected.map { [$0] } ?? [],
                                 primary: selected)
    }

    func migrateProviderSelectionIfNeeded(
        isExistingUser: Bool,
        retainedProviders: Set<ProviderID>
    ) {
        guard !hasInitializedProviderSelection, isExistingUser else { return }
        let legacyProviders: Set<ProviderID> = [.claude, .codex, .grok, .gemini]
        let enabled = legacyProviders.union(
            retainedProviders.filter(ProviderCatalog.isUsageSupported))
        replaceProviderSelection(enabled: enabled,
                                 primary: enabled.contains(.claude)
                                    ? .claude : ProviderCatalog.ordered(enabled).first)
    }

    func setProviderEnabled(_ provider: ProviderID, enabled: Bool) {
        guard !enabled || ProviderCatalog.isUsageSupported(provider) else { return }
        var selected = enabledProviderIDs
        let changed = enabled
            ? selected.insert(provider).inserted
            : selected.remove(provider) != nil
        guard changed else { return }

        let primary = primaryProviderID
        let nextPrimary: ProviderID?
        if enabled, primary == nil {
            nextPrimary = provider
        } else if !enabled, primary == provider {
            nextPrimary = ProviderCatalog.ordered(selected).first
        } else {
            nextPrimary = primary
        }
        persistProviderSelection(enabled: selected, primary: nextPrimary)
    }

    func setPrimaryProvider(_ provider: ProviderID) {
        guard enabledProviderIDs.contains(provider), primaryProviderID != provider else {
            return
        }
        objectWillChange.send()
        defaults.set(provider.rawValue, forKey: Key.primaryProviderID)
    }

    func replaceProviderSelection(enabled: Set<ProviderID>,
                                  primary: ProviderID?) {
        let supported = enabled.filter(ProviderCatalog.isUsageSupported)
        let resolvedPrimary = primary.flatMap { supported.contains($0) ? $0 : nil }
            ?? ProviderCatalog.ordered(supported).first
        persistProviderSelection(enabled: supported, primary: resolvedPrimary)
    }

    private func persistProviderSelection(enabled: Set<ProviderID>,
                                          primary: ProviderID?) {
        objectWillChange.send()
        encode(enabled, for: Key.enabledProviderIDs)
        if let primary {
            defaults.set(primary.rawValue, forKey: Key.primaryProviderID)
        } else {
            defaults.removeObject(forKey: Key.primaryProviderID)
        }
        defaults.set(true, forKey: Key.hasInitializedProviderSelection)
    }

    /// Off by default. Reading transcripts means opening files that contain
    /// everything the user has typed, so this is theirs to turn on knowingly.
    var sessionEvidenceEnabled: Bool {
        get { defaults.bool(forKey: Key.sessionEvidenceEnabled) }
        set { defaults.set(newValue, forKey: Key.sessionEvidenceEnabled) }
    }

    /// Off by default, and deliberately its own consent: Activity Breakdown
    /// reads recent Claude Code and Codex user messages to classify them
    /// locally. Turning on Context evidence or Continuity Mode must never turn
    /// this on, and turning this on must never turn either of those on.
    ///
    /// Deleting the aggregates on opt-out belongs to the async coordinator
    /// path, not to this synchronous setter.
    var activityBreakdownEnabled: Bool {
        get { defaults.bool(forKey: Key.activityBreakdownEnabled) }
        set {
            guard newValue != activityBreakdownEnabled else { return }
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.activityBreakdownEnabled)
        }
    }

    /// Off by default, and its own consent again: Adaptive Spike Guard watches
    /// the same local evidence Activity Breakdown reads, but for a different
    /// purpose, so neither may turn the other on. It shares the evidence hub
    /// with Activity Breakdown — either consent alone is enough to scan.
    ///
    /// Deleting the stored events on opt-out belongs to the async coordinator
    /// path, not to this synchronous setter.
    var spikeGuardEnabled: Bool {
        get { defaults.bool(forKey: Key.spikeGuardEnabled) }
        set {
            guard newValue != spikeGuardEnabled else { return }
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.spikeGuardEnabled)
        }
    }

    /// Off by default. Continuity Mode may read recent Claude Code and Codex
    /// message text for a local handoff preview — separate from Context Ledger
    /// tool-name aggregation consent.
    var continuityEnabled: Bool {
        get { defaults.bool(forKey: Key.continuityEnabled) }
        set {
            guard newValue != continuityEnabled else { return }
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.continuityEnabled)
            // Opting out deletes tracked handoffs immediately rather than
            // leaving them to expire.
            if !newValue {
                defaults.removeObject(forKey: Key.continuityRelayReceipts)
            }
        }
    }

    /// Defaults on. Only meaningful while Continuity Mode and global alerts
    /// are both enabled; the UI disables the toggle otherwise.
    var continuityAlertsEnabled: Bool {
        get { defaults.object(forKey: Key.continuityAlertsEnabled) as? Bool ?? true }
        set {
            guard newValue != continuityAlertsEnabled else { return }
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.continuityAlertsEnabled)
        }
    }

    /// Non-sensitive notification debounce only — suggestion fingerprint and
    /// delivery date. Never stores transcript, project, or Git content.
    var continuityAlertMemory: ContinuityAlertMemory {
        get { decode(Key.continuityAlertMemory) ?? ContinuityAlertMemory() }
        set { encode(newValue, for: Key.continuityAlertMemory) }
    }

    /// Tracked handoffs — provider IDs, opaque session fingerprints, a hashed
    /// project fingerprint, timestamps, and Git baseline facts. Never prompts,
    /// handoff Markdown, file names, or repository paths.
    ///
    /// This storage exists only while Continuity Mode is on: reads return
    /// nothing and writes are refused while it is off, and the opt-out deletes
    /// the key outright.
    var continuityRelayReceipts: [ContinuityRelayReceipt] {
        get {
            guard continuityEnabled else { return [] }
            return decode(Key.continuityRelayReceipts) ?? []
        }
        set {
            guard continuityEnabled else { return }
            encode(newValue, for: Key.continuityRelayReceipts)
        }
    }

    // MARK: - Stored values

    /// What the user pays. Never fetched or guessed — only what they entered.
    var plans: [ProviderID: SubscriptionPlan] {
        get { decode(Key.plans) ?? [:] }
        set { encode(newValue, for: Key.plans) }
    }

    /// In-flight billing periods, keyed "Provider:label".
    var periodTrackers: [String: PeriodTracker] {
        get { decode(Key.periodTrackers) ?? [:] }
        set { encode(newValue, for: Key.periodTrackers) }
    }

    /// Which alerts have already fired, so none repeats across a relaunch.
    var alertMemory: NotificationPlanning.Memory {
        get { decode(Key.alertState) ?? NotificationPlanning.Memory() }
        set { encode(newValue, for: Key.alertState) }
    }

    // MARK: - Coding

    private func decode<T: Decodable>(_ key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder.llmUsage.decode(T.self, from: data)
    }

    private func encode<T: Encodable>(_ value: T, for key: String) {
        guard let data = try? JSONEncoder.llmUsage.encode(value) else { return }
        defaults.set(data, forKey: key)
    }
}

extension SettingsStore: ContinuityRelayStoring {}

/// Which alerts have fired for one provider/window/period, so none repeats.
struct AlertRecord: Codable, Equatable, Sendable {
    var state: ForecastState?
    var notifiedUnsafe = false
    var notifiedThreshold = false
    var notifiedReset = false

    init(state: ForecastState? = nil, notifiedUnsafe: Bool = false,
         notifiedThreshold: Bool = false, notifiedReset: Bool = false) {
        self.state = state
        self.notifiedUnsafe = notifiedUnsafe
        self.notifiedThreshold = notifiedThreshold
        self.notifiedReset = notifiedReset
    }

    private enum CodingKeys: String, CodingKey {
        case state, notifiedUnsafe, notifiedThreshold, notifiedReset
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decodeIfPresent(ForecastState.self, forKey: .state)
        notifiedUnsafe = try container.decodeIfPresent(
            Bool.self, forKey: .notifiedUnsafe) ?? false
        notifiedThreshold = try container.decodeIfPresent(
            Bool.self, forKey: .notifiedThreshold) ?? false
        notifiedReset = try container.decodeIfPresent(
            Bool.self, forKey: .notifiedReset) ?? false
    }
}
