import AppKit

/// Resolves the app Launch Services would use to open a scanned file, opens
/// it, and reveals it in Finder — all through one seam so `ContextRowView`
/// never fires a synchronous Launch Services call from `body`. Everything
/// here is read-only: nothing writes to, renames, moves, deletes, or
/// reassigns the default app of a file QuotaBar merely scanned.
@MainActor
enum FileOpener {

    /// nil when no handler is registered OR the file no longer exists — one
    /// check covers both, so callers never have to ask which. Callers must
    /// treat nil as "do not call `open`" (see `canOpen`), not just as
    /// "unknown app name": calling `open` anyway surfaces a modal
    /// "choose an application" panel from CoreServicesUIAgent.
    static func handler(for url: URL) -> URL? {
        NSWorkspace.shared.urlForApplication(toOpen: url)
    }

    /// Whether it is safe to call `open(_:)`. False exactly when `handler`
    /// found nothing — the one case that must never reach `open`, because
    /// macOS answers a nil handler by popping a system "choose an
    /// application" panel out of a menu-bar widget.
    nonisolated static func canOpen(handler: URL?) -> Bool { handler != nil }

    /// Launch Services accepting the request is all `true` means — never
    /// build UI on it. `false` is a reliable negative: the file vanished
    /// between the scan and the click.
    @discardableResult
    static func open(_ url: URL) -> Bool { NSWorkspace.shared.open(url) }

    /// `activateFileViewerSelecting` reports nothing back, so there is
    /// nothing here to confirm to the caller.
    static func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    /// The handler app's display name, ".app" trimmed. `displayName`
    /// includes the suffix when the user has Finder set to show all
    /// extensions; `CFBundleDisplayName` ("Code") never does, so trimming
    /// keeps the label consistent either way.
    nonisolated static func name(of app: URL) -> String {
        trimAppSuffix(FileManager.default.displayName(atPath: app.path))
    }

    /// Split out from `name(of:)` so the trimming rule is testable against a
    /// fixed string, independent of this machine's real Finder preference
    /// (which decides whether `displayName` even includes ".app").
    nonisolated static func trimAppSuffix(_ name: String) -> String {
        name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// The label for a row's Open action, covering every state a file can be
    /// in. Never hardcodes an editor name — it is always derived from
    /// `handler`, per row.
    ///
    /// `sharedConfigName` overrides the app name for `.mcpServer` rows: a
    /// dozen of them can share one config path, and "Open in Visual Studio
    /// Code" repeated on every row would not explain why they all lead to
    /// the same file. Pass the abbreviated path (e.g. "~/.claude.json") to
    /// name it instead.
    nonisolated static func openTitle(handler: URL?, fileExists: Bool,
                                       sharedConfigName: String? = nil) -> String {
        guard let handler else {
            return fileExists ? "No app is set to open this file" : "This file no longer exists"
        }
        if let sharedConfigName { return "Open \(sharedConfigName)" }
        return "Open in \(name(of: handler))"
    }
}
