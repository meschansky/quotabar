import AppKit
import SwiftUI

/// A control that opens the Settings window.
///
/// There is no supported way to *call* "open settings" as an action, so this is
/// a view rather than a closure. On macOS 14 and later that is `SettingsLink`;
/// before that, the only route was a private selector on `NSApplication`.
///
/// The selector is never sent blind. `showSettingsWindow:` and
/// `showPreferencesWindow:` have both come and gone across releases — on macOS
/// 26 neither exists, and sending one raised
/// `NSInvalidArgumentException: unrecognized selector`, which froze the app.
struct SettingsOpener<Label: View>: View {
    @ViewBuilder var label: () -> Label

    var body: some View {
        if #available(macOS 14, *) {
            SettingsLink(label: label)
        } else {
            Button(action: { LegacySettingsWindow.open() }, label: label)
        }
    }
}

/// Just enough of `NSApplication` to decide which selector is safe to send.
///
/// A protocol rather than the class itself because `NSApplication` is a
/// singleton — a test cannot make a second one to stand in for another macOS
/// release.
protocol SelectorResponding {
    func responds(to selector: Selector!) -> Bool
}

extension NSApplication: SelectorResponding {}

@MainActor
enum LegacySettingsWindow {
    /// Selectors AppKit has used for this over the years, newest first.
    nonisolated static let candidates = ["showSettingsWindow:",
                                         "showPreferencesWindow:"]

    /// The first selector this system actually implements, or nil.
    ///
    /// Returning nil is a normal outcome, not a failure: the caller does
    /// nothing rather than crashing the app.
    nonisolated static func availableSelector(
        for application: any SelectorResponding
    ) -> Selector? {
        candidates.map { Selector($0) }.first { application.responds(to: $0) }
    }

    static func open(application: NSApplication = NSApplication.shared) {
        guard let selector = availableSelector(for: application) else { return }
        application.activate(ignoringOtherApps: true)
        application.perform(selector, with: nil)
    }
}
