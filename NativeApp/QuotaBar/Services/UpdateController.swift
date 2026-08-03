import Foundation
import Sparkle

/// The part of the updater this app uses, so the Settings button can be tested
/// without a real feed, a real signature, or a network.
///
/// Main-actor isolated because Sparkle's own updater is, on every SDK we build
/// against.
@MainActor
protocol UpdateChecking: AnyObject {
    var canCheckForUpdates: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    func checkForUpdates()
}

/// Drives "Check for Updates" and keeps the button honest about its state.
///
/// Updates are entirely optional: if the updater cannot start — no feed
/// configured, no signing key, a Debug build — the app carries on and the
/// button simply reports that updates are unavailable.
@MainActor
final class UpdateController: ObservableObject {

    @Published private(set) var isChecking = false
    @Published private(set) var isAvailable: Bool

    private let checker: (any UpdateChecking)?
    private let settings: SettingsStore

    init(checker: (any UpdateChecking)?, settings: SettingsStore) {
        self.checker = checker
        self.settings = settings
        self.isAvailable = checker?.canCheckForUpdates ?? false
        checker?.automaticallyChecksForUpdates = settings.automaticUpdates
    }

    func checkForUpdates() {
        guard let checker, checker.canCheckForUpdates, !isChecking else { return }
        isChecking = true
        checker.checkForUpdates()
        // Sparkle drives its own window from here; the button re-enables as soon
        // as the request has been handed over.
        isChecking = false
        isAvailable = checker.canCheckForUpdates
    }

    func setAutomaticUpdates(_ enabled: Bool) {
        settings.automaticUpdates = enabled
        checker?.automaticallyChecksForUpdates = enabled
    }
}

/// Sparkle, wrapped.
///
/// Created lazily rather than at launch: a missing or malformed feed must never
/// stop the app starting.
@MainActor
final class SparkleUpdateChecker: UpdateChecking {

    private let controller: SPUStandardUpdaterController

    /// Returns nil when no feed is configured, which is the case for every
    /// Debug build.
    init?(bundle: Bundle = .main) {
        guard let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), url.scheme?.hasPrefix("http") == true,
              let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              !key.isEmpty else { return nil }
        controller = SPUStandardUpdaterController(startingUpdater: true,
                                                  updaterDelegate: nil,
                                                  userDriverDelegate: nil)
    }

    var canCheckForUpdates: Bool { controller.updater.canCheckForUpdates }

    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    func checkForUpdates() {
        controller.updater.checkForUpdates()
    }
}
