import AppKit
import Foundation
import ServiceManagement

/// Whether the app is set to open at login.
enum LoginItemStatus: Equatable, Sendable {
    case enabled
    case notRegistered
    /// The user must approve it in System Settings; we cannot do it for them.
    case requiresApproval
    case notFound
}

/// The part of `SMAppService` this app uses, so the toggle can be tested
/// without touching the real login-item database.
protocol LoginItemControlling: Sendable {
    func register() throws
    func unregister() throws
    func currentStatus() -> LoginItemStatus
}

struct SystemLoginItem: LoginItemControlling {
    func register() throws { try SMAppService.mainApp.register() }

    func unregister() throws { try SMAppService.mainApp.unregister() }

    func currentStatus() -> LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        default: .notRegistered
        }
    }
}

/// Keeps the stored preference and the system's actual state in step, and
/// reports honestly when only the user can finish the job.
@MainActor
final class LoginItemService: ObservableObject {

    @Published private(set) var status: LoginItemStatus
    /// Set when registering failed, for the settings pane to show.
    @Published private(set) var lastErrorMessage: String?

    private let control: any LoginItemControlling
    private let settings: SettingsStore

    init(control: any LoginItemControlling = SystemLoginItem(),
         settings: SettingsStore) {
        self.control = control
        self.settings = settings
        self.status = control.currentStatus()
    }

    var requiresUserApproval: Bool { status == .requiresApproval }

    func setEnabled(_ enabled: Bool) {
        lastErrorMessage = nil
        do {
            if enabled {
                try control.register()
            } else {
                try control.unregister()
            }
            settings.launchAtLogin = enabled
        } catch {
            // Never claim it worked: leave the preference where it was and say so.
            lastErrorMessage = enabled
                ? "Could not add LLM Usage to your login items."
                : "Could not remove LLM Usage from your login items."
        }
        status = control.currentStatus()
    }

    func refreshStatus() {
        status = control.currentStatus()
    }

    /// Opens the pane where the user can approve the login item themselves.
    func openLoginItemsSettings() {
        guard let url = URL(string:
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
        else { return }
        NSWorkspace.shared.open(url)
    }
}
